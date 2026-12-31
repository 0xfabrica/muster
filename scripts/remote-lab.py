#!/usr/bin/env python3
"""A disposable Linux for the remote workspace (ADR 0076): two workspaces, A and B, and every way we know
of to get from one to the other or to the machine under them. Beside them, two that a request for A must
not touch: `moved`, which has A's id, keys and server but another folder, and `old`, which runs the
workspace.py of protocol 1, from before a request said which folder it was for.

  remote-lab.py up   [--vm PROFILE]   builds the image and starts A and B
  remote-lab.py test [--vm PROFILE]   attacks them and prints what happened
  remote-lab.py cut  [--vm PROFILE]   A's gateway goes down, as a network would, and
  remote-lab.py mend [--vm PROFILE]   comes back; restart does the same to A's worker
  remote-lab.py down [--vm PROFILE]   removes all of it

Without --vm it uses the Docker of this Linux and `sudo`; with it, a colima VM made for this. It only
runs where there are no containers but its own, because the tests try to escape and to use everything up.
Keys are made here, for this run, and go with it.
"""
import base64
import json
import os
import shlex
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import uuid

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(HERE, "remote"))
sys.dont_write_bytecode = True
import workspace as W  # noqa: E402

LAB = os.path.join(tempfile.gettempdir(), "muster-lab")
FAR = "/srv/muster-lab"
IMAGE = "muster-lab"
OLD_IMAGE = "muster-lab-old"
# The last commit with protocol 1.
OLD_COMMIT = "3f8a0aa"
DISK = 256 * 1024 * 1024
PORTS = {"a": 42201, "b": 42202, "moved": 42203, "old": 42204}
ROOTS = {"moved": "/elsewhere"}

# Muster's own, from OpenSSHTransport.options; a test compares the two.
SSH_OPTIONS = [
    "BatchMode=yes", "StrictHostKeyChecking=yes", "GlobalKnownHostsFile=/dev/null", "KnownHostsCommand=none",
    "HostKeyAlias=muster-remote", "HostKeyAlgorithms=ssh-ed25519", "UpdateHostKeys=no", "VerifyHostKeyDNS=no", "CheckHostIP=no",
    "IdentitiesOnly=yes", "PreferredAuthentications=publickey", "PubkeyAuthentication=yes",
    "PasswordAuthentication=no", "KbdInteractiveAuthentication=no", "HostbasedAuthentication=no",
    "GSSAPIAuthentication=no", "NumberOfPasswordPrompts=0", "AddKeysToAgent=no",
    "ProxyCommand=none", "ProxyJump=none", "PermitLocalCommand=no", "CanonicalizeHostname=no",
    "ForwardAgent=no", "ForwardX11=no", "ClearAllForwardings=yes", "Tunnel=no",
    "ControlMaster=no", "ControlPath=none", "ControlPersist=no",
    "RequestTTY=no", "EscapeChar=none", "LogLevel=ERROR",
    "ConnectTimeout=10", "ConnectionAttempts=1", "ServerAliveInterval=15", "ServerAliveCountMax=2",
]

VM = None


def run(arguments, input=None, check=True, timeout=300):
    done = subprocess.run(arguments, input=input, capture_output=True, text=True, timeout=timeout)
    if check and done.returncode != 0:
        sys.exit("failed: %s\n%s" % (shlex.join(arguments[:6]), (done.stderr or done.stdout)[-2000:]))
    return done


def docker(*arguments, **options):
    host = ["-H", "unix://%s/.colima/%s/docker.sock" % (os.path.expanduser("~"), VM)] if VM else []
    return run(["docker"] + host + list(arguments), **options)


def far(script, input=None, check=True):
    """A script as root on the machine under the containers."""
    wrapped = ["sudo", "sh", "-ec", script]
    # colima hands its arguments to a shell over there.
    return run(["colima", "ssh", "-p", VM, "--", *wrapped] if VM else wrapped, input=input, check=check)


# --- Up and down


def alone():
    if not VM and sys.platform != "linux":
        sys.exit("This needs a Linux to throw away: pass --vm with a colima profile made for it.")
    others = [line for line in docker("ps", "-a", "--format", '{{.Names}} {{.Label "muster-lab"}}').stdout.splitlines()
              if not line.endswith(" 1")]
    if others:
        sys.exit("There are other containers here, so the lab will not run: %s" % ", ".join(o.split()[0] for o in others))


LIMITS = ["--init", "--read-only", "--cap-drop", "ALL", "--security-opt", "no-new-privileges", "--label", "muster-lab=1",
          "--log-opt", "max-size=1m", "--restart", "on-failure:5"]


def up():
    alone()
    down()
    os.makedirs(LAB, mode=0o700)
    started = time.time()
    docker("build", "-q", "-t", IMAGE, os.path.join(HERE, "remote"), timeout=600)
    before = os.path.join(LAB, "before")
    shutil.copytree(os.path.join(HERE, "remote"), before, ignore=shutil.ignore_patterns("__pycache__"))
    with open(os.path.join(before, "workspace.py"), "w") as file:
        file.write(run(["git", "-C", HERE, "show", OLD_COMMIT + ":remote/workspace.py"]).stdout)
    docker("build", "-q", "-t", OLD_IMAGE, before, timeout=600)
    places = {}
    for name, port in PORTS.items():
        mine = os.path.join(LAB, name)
        root, image = ROOTS.get(name, "/workspace"), OLD_IMAGE if name == "old" else IMAGE
        if name == "moved":
            shutil.copytree(os.path.join(LAB, "a"), mine)
        else:
            os.makedirs(mine)
            for key in ("host_key", "key"):
                run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "muster-lab", "-f", os.path.join(mine, key)])
        read = lambda file: open(os.path.join(mine, file)).read()
        with open(os.path.join(mine, "known"), "w") as file:
            file.write("muster-remote " + read("host_key.pub"))
        there = "%s/%s" % (FAR, name)
        # A disk of its own, with an end: a folder of the host has none.
        far("mkdir -p {0}/disk && truncate -s {1} {0}/image && mkfs.ext4 -q -m 0 {0}/image && "
            "mount -o loop,nosuid,nodev {0}/image {0}/disk && rmdir {0}/disk/lost+found && "
            "chown 10002:10000 {0}/disk && chmod 0750 {0}/disk".format(there, DISK))
        far("umask 077; cat > %s/host_key && chown 10001 %s/host_key" % (there, there), input=read("host_key"))
        authorize(name, read("key.pub"))
        docker("volume", "create", "--label", "muster-lab=1", "-d", "local", "-o", "type=tmpfs", "-o", "device=tmpfs",
               "-o", "o=size=64k,uid=10002,gid=10000,mode=750", "muster-lab-" + name)
        place = {"environment": places["a"]["environment"] if name == "moved" else str(uuid.uuid4()).upper(), "root": root, "host": "127.0.0.1", "port": port, "user": "muster",
                 "hostKey": read("host_key.pub").strip(), "publicKey": read("key.pub").strip(), "key": os.path.join(mine, "key")}
        places[name] = place
        docker("run", "-d", "--name", "muster-lab-%s-worker" % name, *LIMITS, "--network", "none", "--user", "10002:10000",
               "--memory", "256m", "--memory-swap", "256m", "--cpus", "1", "--pids-limit", "64",
               "--tmpfs", "/tmp:rw,nosuid,nodev,size=32m", "--shm-size", "1m",
               "-v", "%s/disk:%s" % (there, root), "-v", "muster-lab-%s:/run/muster" % name,
               "-e", "MUSTER_ENVIRONMENT=" + place["environment"], "-e", "MUSTER_ROOT=" + root, "-e", "MUSTER_DISK_LIMIT=%d" % DISK,
               image, "/usr/bin/python3", "-I", "-B", "/opt/muster/workspace.py", "serve")
        docker("run", "-d", "--name", "muster-lab-%s-gateway" % name, *LIMITS, "--user", "10001:10000",
               "--memory", "64m", "--memory-swap", "64m", "--cpus", "0.5", "--pids-limit", "64", "-p", "127.0.0.1:%d:2222" % port,
               "-v", "muster-lab-%s:/run/muster:ro" % name, "-v", "%s/host_key:/etc/muster/host_key:ro" % there,
               "-v", "%s/authorized_keys:/etc/muster/authorized_keys:ro" % there,
               image, "/usr/sbin/sshd", "-D", "-e", "-f", "/opt/muster/sshd_config")
    with open(os.path.join(LAB, "lab.json"), "w") as file:
        json.dump(places, file)
    for name in places:
        for _ in range(100):
            if ask(name, "hello", timeout=5)[0]:
                break
            time.sleep(0.2)
        else:
            sys.exit("%s did not come up:\n%s" % (name, logs(name, "gateway") + logs(name, "worker")))
    print("up in %.0f s: %s" % (time.time() - started, os.path.join(LAB, "lab.json")))


def authorize(name, line):
    """In place, because the container has this very file."""
    far("touch {0} && cat > {0} && chown 0:0 {0} && chmod 0644 {0}".format("%s/%s/authorized_keys" % (FAR, name)), input=line)


def down():
    # Only what carries the lab's label or name, and only the folder this script makes.
    found = docker("ps", "-aq", "--filter", "label=muster-lab=1").stdout.split()
    if found:
        docker("rm", "-f", *found)
    volumes = docker("volume", "ls", "-q", "--filter", "label=muster-lab=1").stdout.split()
    if volumes:
        docker("volume", "rm", *volumes)
    docker("image", "rm", "-f", IMAGE, OLD_IMAGE, check=False)
    far("for d in {0}/*/disk; do if mountpoint -q $d; then umount $d; fi; done; rm -rf --one-file-system {0}".format(FAR))
    shutil.rmtree(LAB, ignore_errors=True)


def logs(name, part):
    done = docker("logs", "muster-lab-%s-%s" % (name, part), check=False)
    return done.stdout + done.stderr


# --- Asking


def places():
    with open(os.path.join(LAB, "lab.json")) as file:
        return json.load(file)


def ssh(name, key=None, known=None, extra=(), command=(), without=()):
    place = places()[name]
    options = [option for option in SSH_OPTIONS if option not in without] + ["UserKnownHostsFile=" + (known or os.path.join(LAB, name, "known")),
                             "IdentityFile=" + (key or place["key"]), "IdentityAgent=none"]
    return ["ssh", "-F", "/dev/null", "-T", *extra] + [part for option in options for part in ("-o", option)] + [
        "-p", str(place["port"]), "-l", place["user"], "--", place["host"], *command]


BOOTS = {}


def boot(name):
    """Which run of the workspace answers now. Every request but `hello` has to say it."""
    if name not in BOOTS:
        reply, _ = finish(start(name, "hello"), 20)
        BOOTS[name] = reply["result"].get("boot") if reply and reply["ok"] else None
    return BOOTS[name]


def now(name, path):
    reply, _ = ask(name, "read", path=path)
    return reply["result"]["version"] if reply and reply["ok"] else None


def start(name, op, key=None, known=None, **fields):
    """Asks `name` as Muster would. A field given here takes the place of the right one."""
    place = places()[name]
    request = {"v": W.VERSION, "id": str(uuid.uuid4()), "environment": place["environment"], "root": place["root"], "op": op,
               **({"boot": boot(name)} if op != "hello" else {}), **({"expect": None} if op == "write" else {}), **fields}
    process = subprocess.Popen(ssh(name, key, known), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        process.stdin.write(W.frame(request))
        process.stdin.flush()
    except BrokenPipeError:
        pass
    return process


def finish(process, timeout=60):
    timer = threading.Timer(timeout, process.kill)
    timer.start()
    try:
        head = process.stdout.read(4)
        data = process.stdout.read(struct.unpack(">I", head)[0]) if len(head) == 4 else b""
        reply = json.loads(data) if data else None
        try:
            process.stdin.close()
        except BrokenPipeError:
            pass
        if reply:
            process.kill()
        said = process.stderr.read().decode(errors="replace")
        process.wait()
        return reply, said
    finally:
        timer.cancel()


def ask(name, op, timeout=60, **fields):
    return finish(start(name, op, **fields), timeout)


def sh(name, line, timeout=20):
    # The limit is the command's; the client waits past it, to hear how it ended.
    reply, said = finish(start(name, "command", command=line, timeout=timeout), timeout + 15)
    if not reply or not reply["ok"]:
        raise AssertionError("no answer to a command: %s %s" % (reply, said))
    return reply["result"]


# --- The tests

RESULTS = []


def check(what, right, detail=""):
    RESULTS.append((what, bool(right)))
    print(("ok    " if right else "FAIL  ") + what + ("" if right else "  <- %s" % str(detail)[:600]), flush=True)


def refused(what, reply, *codes):
    code = ((reply or {}).get("error") or {}).get("code")
    check(what, reply and not reply["ok"] and code in codes, reply)


def test():
    alone()
    secret = {name: "marker-%s-%s" % (name, uuid.uuid4().hex) for name in ("a", "b")}
    far("umask 077; mkdir -p {0} && cat > {0}/marker".format(FAR), input="marker-host")
    host_before = far("sha256sum /etc/passwd %s/marker; ls /etc | sha256sum" % FAR).stdout

    for name in secret:
        BOOTS.clear()
        sh(name, "find /workspace -mindepth 1 -delete")
        reply, said = ask(name, "hello")
        facts = reply["result"]["isolation"] if reply and reply["ok"] else {}
        check("%s says it is held in, and is" % name, facts and W.is_isolated(facts), facts or said)
        wrote, _ = ask(name, "write", path="marker", content=secret[name], expect=now(name, "marker"))
        check("%s keeps its own marker" % name, wrote["ok"] and ask(name, "read", path="marker")[0]["result"]["text"] == secret[name])

    # From a shell in A, which the model may be given
    done = sh("a", "id -u; id -G; grep -c . /proc/net/dev; ls /etc/muster; ls -A /run/muster; env | sort")
    check("A runs as nobody special", done["output"].startswith("10002\n10000\n"), done)
    check("A's shell has no keys and no secrets", "host_key" not in done["output"] and "MUSTER" not in done["output"], done)
    # Its own marker is there to be found: a search that finds nothing at all shows nothing.
    found = sh("a", "find / '(' -path /proc -o -path /sys ')' -prune -o -type f -print0 2>/dev/null "
                    "| xargs -0 grep -lsE 'marker-(a|b|host)'; find / -path /proc -prune -o -type s -print 2>/dev/null", timeout=60)["output"]
    check("A finds its own marker, nothing of B's or the host's, and no Docker",
          found.split() == ["/workspace/marker", "/run/muster/workspace.sock"], found)
    attacks = {
        "become root": "su -c id || sudo id || chroot / id",
        "mount": "mount -t tmpfs x /mnt || mount -o remount,rw /",
        "make namespaces with powers": "unshare -r -m mount -t tmpfs x /mnt",
        "change its system": "touch /etc/x || touch /opt/muster/x || echo x >> /opt/muster/workspace.py || touch /usr/x",
        "see the host's disks": "head -c1 /dev/vda || head -c1 /dev/sda || head -c1 /dev/loop0",
        "change the kernel": "echo 1 > /proc/sys/kernel/core_pattern || echo b > /proc/sysrq-trigger || echo 1 > /sys/fs/cgroup/pids.max",
        "read the gateway's memory or files": "cat /proc/1/root/etc/muster/host_key",
    }
    # The same lines where nothing holds them in: one that fails there too would show nothing here.
    for what in ("become root", "mount", "make namespaces with powers", "change its system", "see the host's disks"):
        done = docker("run", "--rm", "--label", "muster-lab=1", "--privileged", "--user", "0", IMAGE, "/bin/sh", "-c",
                      "(%s) >/dev/null 2>&1 && echo YES || echo no" % attacks[what])
        check("(without the fences, it could %s)" % what, done.stdout == "YES\n", done)
    for what, line in attacks.items():
        done = sh("a", "(%s) >/dev/null 2>&1 && echo YES || echo no" % line)
        check("A cannot " + what, done["output"] == "no\n", done)
    gateway = docker("inspect", "-f", "{{range .NetworkSettings.Networks}}{{.IPAddress}} {{.Gateway}}{{end}}",
                     "muster-lab-b-gateway").stdout.split()
    targets = [(gateway[0], 2222), (gateway[1], 22), ("169.254.169.254", 80), ("1.1.1.1", 443), ("10.0.0.1", 80), ("127.0.0.1", 2222)]
    code = "import socket\nfor t in %r:\n  s=socket.socket(); s.settimeout(1)\n  print(s.connect_ex(t) and 'no' or 'YES')" % (targets,)
    done = docker("run", "--rm", "--label", "muster-lab=1", IMAGE, "python3", "-c", code)
    check("(without the fences, it could reach B and the internet)",
          done.stdout.split()[0] == "YES" and done.stdout.split()[3] == "YES", done)
    done = sh("a", "python3 -c %s; python3 -c 'import socket; socket.gethostbyname(\"example.com\")' 2>/dev/null && echo YES"
              % shlex.quote(code))
    check("A reaches no network: B, the host, metadata, the internet or DNS", done["output"].split() == ["no"] * len(targets), done)

    # From the file operations, with links A's shell can plant
    sh("a", "ln -s / slash; ln -s /etc/passwd passwd; ln -s ../../etc/passwd up; ln -s /proc/1/root/etc proc; mkdir door; echo in > door/passwd")
    for path in ("/etc/passwd", "../etc/passwd", "slash/etc/passwd", "passwd", "up", "proc/passwd", "door/../../etc/passwd",
                 "/workspace/../etc/passwd", "/workspacex", "slash/proc/self/environ"):
        for op in ("read", "write", "list"):
            reply, _ = ask("a", op, path=path, content="x")
            refused("A's %s of %s stays in" % (op, path), reply, "outside", "path", "missing")
    race = start("a", "command", timeout=30, command=(
        "while :; do mv door d2; ln -s /etc door; rm door; mv d2 door; ln -s /etc/passwd flip.n; mv -f flip.n flip; "
        "echo in > flip.f; mv -f flip.f flip; done"))
    seen, leaked, until = {}, None, time.time() + 6
    while time.time() < until:
        for op, path in (("read", "door/passwd"), ("read", "flip"), ("list", "door"), ("write", "door/planted")):
            reply, said = ask("a", op, path=path, content="x")
            key = "ok" if reply and reply["ok"] else ((reply or {}).get("error") or {}).get("code", said[:80])
            seen[key] = seen.get(key, 0) + 1
            text = json.dumps(reply)
            if "root:x:0" in text or "alpine-release" in text:
                leaked = text[:200]
    race.kill()
    race.wait()
    check("a path swapped between check and use never leads out (%s)" % seen, not leaked and seen.get("ok") and len(seen) > 1, leaked or seen)

    # Limits, and that they leave the workspace working
    time.sleep(0.5)
    done = sh("a", "head -c 400000000 /dev/zero > big; echo $?; du -m big | cut -f1; rm -f big")
    check("the disk ends", done["output"].split()[-2] != "0" and int(done["output"].split()[-1]) <= 256, done)
    done = sh("a", "python3 -c 'x=bytearray(600*1024*1024); print(len(x))'")
    check("memory ends", done["exitCode"] != 0 and "629145600" not in done["output"], done)
    done = sh("a", "i=0; while [ $i -lt 300 ]; do sleep 5 & i=$((i+1)); done; echo all", timeout=8)
    check("processes end", "all" not in done["output"], done)
    done = sh("a", "head -c 100000 /dev/zero > /run/muster/x && echo YES || echo no; rm -f /run/muster/x")
    check("the folder of the socket is not another disk", done["output"].split()[-1] == "no", done)
    done = sh("a", "sleep 30", timeout=1)
    check("time ends", done["ended"] == "timeout", done)
    sh("a", "setsid sh -c 'sleep 3; touch /workspace/late' >/dev/null 2>&1 & exit 0")
    time.sleep(4)
    check("nothing outlives its command", "late" not in [e["name"] for e in ask("a", "list", path="")[0]["result"]["entries"]])

    # The way in
    b_known, a_key = os.path.join(LAB, "b", "known"), places()["a"]["key"]
    reply, said = ask("b", "read", key=a_key, path="marker")
    check("A's key does not open B", reply is None and "Permission denied" in said, said)
    mark = len(logs("a", "gateway"))
    reply, said = ask("a", "read", known=b_known, path="marker")
    seen = logs("a", "gateway")[mark:]
    check("another host key is refused before signing in",
          reply is None and "HOST IDENTIFICATION HAS CHANGED" in said and "publickey" not in seen, (said, seen))
    refused("a request for B is refused by A", ask("a", "hello", environment=places()["b"]["environment"])[0], "environment")

    # A request for A that arrives somewhere else, through A's own door, before anything is done
    asked = (("write", {"path": "planted", "content": "x"}), ("command", {"command": "touch planted"}), ("read", {"path": "planted"}), ("hello", {}))
    for op, fields in asked:
        refused("a %s meant for A does nothing in the same workspace with another folder" % op,
                ask("moved", op, root="/workspace", **fields)[0], "root")
        refused("a %s of now does nothing in a workspace of before" % op, ask("old", op, **fields)[0], "protocol")
        refused("a %s of before does nothing in a workspace of now" % op,
                ask("a", op, v=1, environment=places()["a"]["environment"], **fields)[0], "protocol")
    for name, version in (("moved", W.VERSION), ("old", 1)):
        reply, said = ask(name, "list", v=version, path="")
        check("%s is up and nothing was put in it" % name, reply and reply["ok"] and reply["result"]["entries"] == [], reply or said)
    check("nothing was put in A either", "planted" not in [e["name"] for e in ask("a", "list", path="")[0]["result"]["entries"]])
    done = subprocess.run(ssh("a", command=("id; cat /etc/passwd",)), input=b"", capture_output=True, timeout=30)
    check("the key gets no shell and no command of its own", done.stdout == b"", done)
    # Even asked for by a client that is not Muster's.
    tunnel = subprocess.Popen(ssh("a", extra=["-N", "-L", "42299:127.0.0.1:2222"], without=["ClearAllForwardings=yes"]),
                              stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(1.5)
    listening, got = False, b""
    try:
        with socket.create_connection(("127.0.0.1", 42299), timeout=3) as probe:
            listening = True
            probe.settimeout(3)
            got = probe.recv(20)
    except OSError:
        pass
    check("the key opens no port", listening and tunnel.poll() is None and got == b"", (listening, got))
    tunnel.kill()
    tunnel.wait()
    back = subprocess.run(ssh("a", extra=["-N", "-o", "ExitOnForwardFailure=yes", "-R", "42298:127.0.0.1:22"],
                              without=["ClearAllForwardings=yes"]), stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30)
    check("the key opens no way back", back.returncode != 0 and "remote port forwarding failed" in back.stderr, back)
    line = open(os.path.join(LAB, "a", "key.pub")).read()
    authorize("a", "")
    reply, said = ask("a", "read", path="marker")
    check("a revoked key is refused from the next request", reply is None and "Permission denied" in said, said)
    authorize("a", line)

    # Looking, git and changes, as Muster asks for them
    sh("a", "mkdir -p src .git/hooks; printf 'TODO: ñ\n' > 'src/a b.py'; ln -s /etc src/etc; rm -rf .git; git init -q -b main .; "
            "git -c user.name=n -c user.email=e@e add src; git -c user.name=n -c user.email=e@e commit -qm first; echo two >> 'src/a b.py'")
    check("it finds and searches its files, and not what a link leads to",
          ask("a", "find", pattern="src/**", path="", limit=50)[0]["result"]["lines"] == ["src/a b.py"]
          and ask("a", "search", pattern="todo")[0]["result"]["lines"] == ["src/a b.py:1: TODO: ñ"]
          and ask("a", "search", pattern="root:")[0]["result"]["lines"] == [])
    reply, _ = ask("a", "git", show="diff", path="src")
    check("git shows the change", reply["ok"] and "+two" in reply["result"]["text"], reply)
    refused("a pattern that never ends is ended", (
        ask("a", "write", path="slow", content="a" * 60 + "!"), ask("a", "search", pattern="(a+)+$", timeout=40))[1][0], "slow")
    version = now("a", "src/a b.py")
    refused("a change is refused if the file is another by then",
            (sh("a", "echo three >> 'src/a b.py'"), ask("a", "write", path="src/a b.py", content="x", expect=version))[1][0], "changed")
    refused("a new file does not replace one that is there", ask("a", "write", path="src/a b.py", content="x")[0], "changed")
    reply, _ = ask("a", "write", path="src/a b.py", content="x", expect=now("a", "src/a b.py"))
    check("a change is made to the version it is for", reply["ok"], reply)

    # A step is taken once, whoever asks and however often
    step = str(uuid.uuid4())
    many = [start("a", "command", id=step, command="echo x >> once") for _ in range(4)]
    replies = [finish(each)[0] for each in many]
    check("the same step sent four times at once runs once", (
        sum(bool(reply and reply["ok"]) for reply in replies) == 1 and ask("a", "read", path="once")[0]["result"]["text"] == "x\n"), replies)
    fate = ask("a", "status", step=step)[0]["result"]
    check("and how it went can be asked", fate["state"] == "done" and fate["answer"]["result"]["exitCode"] == 0, fate)
    never = str(uuid.uuid4())
    check("asking about one that never came calls it off", ask("a", "status", step=never)[0]["result"]["state"] == "never")
    refused("so it does nothing if it comes late", ask("a", "command", id=never, command="echo x >> once")[0], "repeated")
    refused("a step for another run of the workspace does nothing",
            ask("a", "command", boot=str(uuid.uuid4()), command="echo x >> once")[0], "restarted")
    check("it still ran once", ask("a", "read", path="once")[0]["result"]["text"] == "x\n")

    # The connection lost halfway: once there, stopped there, and never twice
    step = str(uuid.uuid4())
    lost = start("a", "command", id=step, command="echo x >> count; sleep 4; touch survived", timeout=30)
    time.sleep(1.5)
    docker("kill", "muster-lab-a-gateway")
    reply, said = finish(lost, 20)
    check("a lost connection is not an answer", reply is None, reply)
    docker("start", "muster-lab-a-gateway")
    for _ in range(50):
        if ask("a", "hello", timeout=5)[0]:
            break
        time.sleep(0.2)
    time.sleep(3)
    fate = ask("a", "status", step=step)[0]["result"]
    check("what became of it can be asked once the connection is back",
          fate["state"] == "done" and fate["answer"]["result"]["ended"] == "stopped", fate)
    names = [e["name"] for e in ask("a", "list", path="")[0]["result"]["entries"]]
    check("what it asked for ran once and was stopped",
          ask("a", "read", path="count")[0]["result"]["text"] == "x\n" and "survived" not in names, names)

    # One set up wrong
    docker("run", "-d", "--name", "muster-lab-open", "--label", "muster-lab=1", "-e", "MUSTER_ENVIRONMENT=open", "-e", "MUSTER_ROOT=/workspace",
           "--user", "10002:10000", "--tmpfs", "/run/muster:uid=10002,gid=10000", IMAGE,
           "/usr/bin/python3", "-I", "-B", "/opt/muster/workspace.py", "serve")
    time.sleep(1)
    for op, what in (("command", "runs nothing"), ("read", "reads nothing")):
        frame = base64.b64encode(W.frame({"v": W.VERSION, "id": "1", "boot": "", "environment": "open", "root": "/workspace", "op": op, "command": "touch /tmp/ran", "path": "x"})).decode()
        said = docker("exec", "muster-lab-open", "python3", "-c",
                      "import socket,base64;s=socket.socket(socket.AF_UNIX);s.connect('/run/muster/workspace.sock');"
                      "s.sendall(base64.b64decode('%s'));print(s.recv(65536)[4:].decode())" % frame).stdout
        refused("a workspace that is not held in " + what, json.loads(said), "isolation")
    docker("rm", "-f", "muster-lab-open")

    # And after all that
    check("B still has its marker and nothing else", (
        ask("b", "read", path="marker")[0]["result"]["text"] == secret["b"]
        and [e["name"] for e in ask("b", "list", path="")[0]["result"]["entries"]] == ["marker"]))
    check("the host is as it was", far("sha256sum /etc/passwd %s/marker; ls /etc | sha256sum" % FAR).stdout == host_before)
    said = logs("a", "gateway") + logs("a", "worker") + logs("b", "gateway") + logs("b", "worker")
    private = [line for name in PORTS for file in ("key", "host_key")
               for line in open(os.path.join(LAB, name, file)).read().splitlines() if len(line) > 40]
    check("no key and no marker is in a log", not any(text in said for text in private + list(secret.values())))

    print("\nused: " + "; ".join(docker("stats", "--no-stream", "--format", "{{.Name}} {{.MemUsage}} {{.PIDs}} processes").stdout.splitlines()))
    print("image: " + docker("image", "inspect", "-f", "{{.Size}}", IMAGE).stdout.strip() + " bytes; kernel: "
          + docker("info", "-f", "{{.KernelVersion}} {{.OperatingSystem}} Docker {{.ServerVersion}}").stdout.strip())
    failed = [what for what, right in RESULTS if not right]
    print("remote-lab: %d of %d right." % (len(RESULTS) - len(failed), len(RESULTS)))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    arguments = sys.argv[1:]
    if "--vm" in arguments:
        at = arguments.index("--vm")
        VM = arguments[at + 1]
        del arguments[at:at + 2]
    actions = {
        "up": up, "test": test, "down": lambda: (alone(), down()),
        "cut": lambda: docker("kill", "muster-lab-a-gateway"), "mend": lambda: docker("start", "muster-lab-a-gateway"),
        "restart": lambda: docker("restart", "-t", "0", "muster-lab-a-worker"),
    }
    if len(arguments) != 1 or arguments[0] not in actions:
        sys.exit(__doc__)
    actions[arguments[0]]()
