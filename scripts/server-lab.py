#!/usr/bin/env python3
"""Muster Server in containers, with two workspaces and a model that says what the test wrote (ADR 0078).

  scripts/server-lab.py build --vm NAME   builds the images there
  scripts/server-lab.py test  --vm NAME   sets everything up, tries to break it, and takes it down
  scripts/server-lab.py up    --vm NAME   leaves it running, to look at
  scripts/server-lab.py down  --vm NAME

NAME is a colima profile made to be thrown away; without --vm, this machine is, and it has to be Linux. Nothing here has a way out to a network, and the key is made up.
It refuses to run beside containers that are not its own (`--beside NAME` lets one be there).
"""
import concurrent.futures
import json
import os
import shlex
import subprocess
import sys
import time
import uuid

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FAR = "/srv/muster-server-lab"
SERVER, WORKSPACE = "muster-server", "muster-workspace"
LABEL = "muster-server-lab"
KEY = "sk-lab-" + uuid.uuid4().hex
VM, BESIDE = "", set()
LIMITS = ["--init", "--read-only", "--cap-drop", "ALL", "--security-opt", "no-new-privileges", "--label", LABEL + "=1", "--log-opt", "max-size=1m"]
PLACES = {name: str(uuid.uuid4()).upper() for name in ("a", "b")}
MATES = {"Ada": str(uuid.uuid4()).upper(), "Bo": str(uuid.uuid4()).upper()}

# A provider that speaks like OpenAI's, says each round once, and remembers what it was asked and with which key.
MODEL = r'''
import http.server, json, socketserver, sys, threading, time
rounds, seen, lock = [], [], threading.Lock()
class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *_): pass
    def reply(self, value):
        data = json.dumps(value).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def do_GET(self):
        with lock: self.reply(seen)
    def piece(self, text):
        data = text.encode(); self.wfile.write(b"%x\r\n" % len(data) + data + b"\r\n"); self.wfile.flush()
    def say(self, delta, finish=None):
        self.piece("data: " + json.dumps({"choices": [{"delta": delta, "finish_reason": finish}]}) + "\n\n")
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path == "/lab":
            with lock: rounds[:] = body; seen.clear()
            return self.reply(True)
        with lock:
            seen.append({"auth": self.headers.get("Authorization"), "body": body})
            say = rounds.pop(0) if rounds else {"text": "Nothing more."}
        if "status" in say:
            data = json.dumps({"error": {"message": say["say"].replace("KEY", (self.headers.get("Authorization") or "").split(" ")[-1])}}).encode()
            self.send_response(say["status"]); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data); return
        if "elsewhere" in say:
            self.send_response(307); self.send_header("Location", say["elsewhere"]); self.send_header("Content-Length", "0"); self.end_headers(); return
        self.send_response(200); self.send_header("Content-Type", "text/event-stream"); self.send_header("Transfer-Encoding", "chunked"); self.end_headers()
        if "cut" in say:
            self.say({"content": say["cut"]}); time.sleep(0.1); self.close_connection = True; self.connection.close(); return
        for letter in say.get("text", ""): self.say({"content": letter})
        if "call" in say:
            name, arguments = say["call"]; text = json.dumps(arguments)
            self.say({"tool_calls": [{"index": 0, "id": "call_%d" % len(seen), "function": {"name": name, "arguments": ""}}]})
            for at in range(0, len(text), 7): self.say({"tool_calls": [{"index": 0, "function": {"arguments": text[at:at + 7]}}]})
        self.say({}, "tool_calls" if "call" in say else "stop"); self.piece("data: [DONE]\n\n"); self.piece("")
class Server(socketserver.ThreadingMixIn, http.server.HTTPServer): daemon_threads = True
Server(("0.0.0.0", 8080), Handler).serve_forever()
'''


def run(arguments, input=None, check=True, timeout=120):
    done = subprocess.run(arguments, input=input, capture_output=True, text=True, timeout=timeout)
    if check and done.returncode != 0:
        sys.exit("failed: %s\n%s" % (shlex.join(arguments[:9]), (done.stderr or done.stdout)[-1500:]))
    return done


def docker(*arguments, **options):
    return run(["docker", *(["-H", "unix://%s/.colima/%s/docker.sock" % (os.path.expanduser("~"), VM)] if VM else []), *arguments], **options)


def far(script, input=None, check=True):
    return run([*(["colima", "ssh", "-p", VM, "--"] if VM else []), "sudo", "sh", "-ec", script], input=input, check=check)


def name(part):
    return "%s-%s" % (LABEL, part)


# --- Up and down


def build():
    for image, file in ((SERVER, "server/Dockerfile"), (WORKSPACE, "remote/Dockerfile")):
        context = HERE if image == SERVER else os.path.join(HERE, "remote")
        print(docker("build", "-q", "-t", image, "-f", os.path.join(HERE, file), context, timeout=1800).stdout.strip(), image)


def alone():
    if not VM and sys.platform != "linux":
        sys.exit("This needs a Linux to throw away: pass --vm with a colima profile made for it.")
    others = [line.split()[0] for line in docker("ps", "-a", "--format", '{{.Names}} {{.Label "%s"}}' % LABEL).stdout.splitlines()
              if not line.endswith(" 1") and line.split()[0] not in BESIDE]
    if others:
        sys.exit("There are other containers here, so the lab will not run: %s" % ", ".join(others))


def disk(path, size, owner):
    """A disk of its own, with an end."""
    far("mkdir -p {0}.d && truncate -s {1} {0}.img && mkfs.ext4 -q -m 0 {0}.img && mount -o loop,nosuid,nodev {0}.img {0}.d && "
        "rmdir {0}.d/lost+found && chown {2} {0}.d && chmod 0700 {0}.d".format(path, size, owner))


def configuration(**changes):
    return {**{
        "owner": "Marta", "data": "/var/lib/muster", "control": "/run/muster-server/control.sock",
        "provider": {"name": "Lab", "url": "http://model:8080/v1", "model": "lab-1", "keyFile": "/run/secrets/provider-key", "allowsPlainHTTP": True},
        "workspaces": [{"id": PLACES[at], "name": "Box " + at.upper(), "root": "/workspace", "socket": "/run/workspace/%s/workspace.sock" % at} for at in PLACES],
        "teammates": [{"id": MATES["Ada"], "name": "Ada", "workspace": PLACES["a"], "reads": "free"}, {"id": MATES["Bo"], "name": "Bo", "workspace": PLACES["b"]}],
    }, **changes}


def workspace(at):
    docker("run", "-d", "--name", name("workspace-" + at), *LIMITS, "--network", "none", "--user", "10002:10000", "--memory", "256m",
           "--memory-swap", "256m", "--cpus", "1", "--pids-limit", "64", "--tmpfs", "/tmp:rw,nosuid,nodev,size=32m", "--shm-size", "1m",
           "-v", "%s/%s.d:/workspace" % (FAR, at), "-v", name("socket-" + at) + ":/run/muster",
           "-e", "MUSTER_ENVIRONMENT=" + PLACES[at], "-e", "MUSTER_ROOT=/workspace", "-e", "MUSTER_DISK_LIMIT=%d" % (32 << 20),
           WORKSPACE, "/usr/bin/python3", "-I", "-B", "/opt/muster/workspace.py", "serve")


def server(called="server", data="data", start=True, command=("run",)):
    docker("run" if start else "create", *(["-d"] if start else []), "--name", name(called), *LIMITS, "--network", name("net"), "--user", "10010:10010",
           "--group-add", "10000", "--memory", "512m", "--memory-swap", "512m", "--cpus", "2", "--pids-limit", "128",
           "--tmpfs", "/tmp:rw,nosuid,nodev,noexec,size=16m", "--tmpfs", "/run/muster-server:rw,nosuid,nodev,noexec,size=1m,uid=10010,gid=10010,mode=0700",
           "-v", "%s/%s.d:/var/lib/muster" % (FAR, data), "-v", FAR + "/server.json:/etc/muster/server.json:ro",
           "-v", FAR + "/provider-key:/run/secrets/provider-key:ro",
           *[part for at in PLACES for part in ("-v", "%s:/run/workspace/%s:ro" % (name("socket-" + at), at))], SERVER, *command)


def up():
    alone()
    down()
    far("install -d -m 0755 %s" % FAR)
    for at in PLACES:
        disk("%s/%s" % (FAR, at), 32 << 20, "10002:10000")
        docker("volume", "create", "--label", LABEL + "=1", "-d", "local", "-o", "type=tmpfs", "-o", "device=tmpfs",
               "-o", "o=size=64k,uid=10002,gid=10000,mode=750", name("socket-" + at))
    disk(FAR + "/data", 24 << 20, "10010:10010")
    far("cat > {0}/provider-key && chown 10010:10010 {0}/provider-key && chmod 0400 {0}/provider-key".format(FAR), input=KEY + "\n")
    far("cat > {0}/server.json && chmod 0644 {0}/server.json".format(FAR), input=json.dumps(configuration()))
    docker("network", "create", "--internal", "--label", LABEL + "=1", name("net"))
    docker("run", "-d", "--name", name("model"), *LIMITS, "--network", name("net"), "--network-alias", "model", "--user", "10003:10003", WORKSPACE,
           "/usr/bin/python3", "-I", "-c", MODEL)
    for at in PLACES:
        workspace(at)
    server()
    ready()


def down():
    found = docker("ps", "-aq", "--filter", "label=%s=1" % LABEL).stdout.split()
    if found:
        docker("rm", "-f", *found)
    for kind in ("volume", "network"):
        left = docker(kind, "ls", "-q", "--filter", "label=%s=1" % LABEL).stdout.split()
        if left:
            docker(kind, "rm", *left)
    far("for d in {0}/*.d; do if mountpoint -q $d; then umount $d; fi; done; rm -rf --one-file-system {0}".format(FAR))


# --- Talking to it


def ask(*words, at="server", check=True):
    """A command from its owner, in a process that ends at once: nobody stays connected."""
    done = docker("exec", name(at), "/usr/bin/muster-server", *words, check=False)
    if check and done.returncode != 0:
        raise AssertionError("%s: %s" % (words[0], done.stderr.strip() or done.stdout.strip()[-300:]))
    return json.loads(done.stdout) if done.returncode == 0 else done.stderr.strip()


def until(what, seconds=20):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        try:
            value = what()
            if value:
                return value
        except (AssertionError, json.JSONDecodeError):
            pass
        time.sleep(0.15)
    return None


def ready(at="server"):
    if not until(lambda: ask("health", "--ready", at=at)["ready"], 30):
        sys.exit("The server did not come up:\n" + docker("logs", name(at), check=False).stderr[-1500:])


def model(*rounds):
    code = "import urllib.request as u,sys; u.urlopen(u.Request('http://127.0.0.1:8080/lab', data=sys.stdin.buffer.read(), method='POST')).read()"
    docker("exec", "-i", name("model"), "/usr/bin/python3", "-I", "-c", code, input=json.dumps(rounds))


def asked():
    code = "import urllib.request as u; print(u.urlopen('http://127.0.0.1:8080/lab').read().decode())"
    return json.loads(docker("exec", name("model"), "/usr/bin/python3", "-I", "-c", code).stdout)


def there(script, at="a", check=False):
    """Something run in a workspace as what a teammate runs there: the same user, the same container."""
    return docker("exec", "-w", "/workspace", name("workspace-" + at), "/bin/sh", "-c", script, check=check)


def mate(called="Ada"):
    return next(each for each in ask("teammates") if each["name"] == called)


def status(called="Ada"):
    return mate(called)["status"]


def ended(called="Ada", seconds=25):
    return until(lambda: status(called) not in ("working", "waiting", "recovering", "idle") and status(called), seconds)


def card(called="Ada"):
    return until(lambda: mate(called)["card"])


def said(called="Ada"):
    return [each["text"] for each in ask("messages", called) if each["role"] == "assistant" and "card" not in each]


def kill(*parts):
    for part in parts:
        docker("kill", "-s", "KILL", name(part))


def start(*parts):
    for part in parts:
        docker("start", name(part))


def lines(path, at="a"):
    done = there("cat " + path, at)
    return len(done.stdout.splitlines()) if done.returncode == 0 else 0


def command(line, **more):
    return {"call": ["run_command", {"command": line, "reason": "because", **more}]}


# --- The checks

RESULTS = []


def check(what, right, detail=""):
    RESULTS.append(bool(right))
    print("%s %s%s" % ("ok  " if right else "BAD ", what, "" if right else "  <- %s" % str(detail)[:400]), flush=True)


def holds_itself_in():
    facts = json.loads(docker("inspect", name("server")).stdout)[0]
    host = facts["HostConfig"]
    check("the server is not root, has no capabilities and cannot gain any", facts["Config"]["User"] == "10010:10010" and host["CapDrop"] == ["ALL"]
          and "no-new-privileges" in host["SecurityOpt"] and host["ReadonlyRootfs"], host)
    check("no port of it is open to anyone", not host["PortBindings"] and not facts["Config"].get("ExposedPorts"), host["PortBindings"])
    listening = docker("run", "--rm", "--label", LABEL + "=1", "--network", "container:" + name("server"), WORKSPACE, "/bin/sh", "-c",
                       "cat /proc/net/tcp /proc/net/tcp6 | awk '$4 == \"0A\" { print $2 }'").stdout.split()
    # Docker answers names on 127.0.0.11 inside every container.
    check("it listens on no address", all(each.startswith("0B00007F:") for each in listening), listening)
    check("the key is not in what Docker shows of it", KEY not in json.dumps(facts))
    check("there is no shell in it", docker("exec", name("server"), "/bin/sh", "-c", "true", check=False).returncode != 0)
    check("its health is told by its exit", docker("exec", name("server"), "/usr/bin/muster-server", "health", check=False).returncode == 0)


def works_alone():
    there("echo red > note.txt", check=True)
    model({"call": ["read_file", {"path": "note.txt"}]}, {"text": "It says réd."})
    first = str(uuid.uuid4())
    ask("send", "Ada", "What does the note say?", "--id", first)
    check("a task that is allowed ends with nobody connected", ended() == "done" and said()[-1:] == ["It says réd."], (status(), said()))
    check("its key goes to the provider and to nobody else", all(each["auth"] == "Bearer " + KEY for each in asked()) and KEY not in json.dumps([each["body"] for each in asked()]))
    check("the same message twice is one", ask("send", "Ada", "What does the note say?", "--id", first)["new"] is False and len(asked()) == 2)
    model({"call": ["look_at_app", {"app": "Finder"}]}, {"call": ["read_web", {"url": "http://model:8080"}]}, {"call": ["ask_teammate", {"teammate": "Bo", "request": "x"}]},
          {"text": "None of those."})
    ask("send", "Ada", "Use the Mac")
    check("no tool of a Mac is there", ended() == "done" and said()[-1] == "None of those.", said())
    offered = {tool["function"]["name"] for tool in asked()[0]["body"]["tools"]}
    check("only what acts in the workspace is offered", offered == {
        "list_files", "find_files", "read_file", "search_files", "read_git", "write_file", "edit_file", "run_command", "job_output", "job_kill", "job_list"}, offered)


def waits_and_is_answered_once():
    model(command("echo x >> once"), {"text": "Done."})
    ask("send", "Ada", "Do it")
    waiting = card()
    check("one that needs a yes stops at a card", waiting and status() == "waiting" and lines("once") == 0, status())
    shown = ask("card", waiting)["card"]
    check("the card shows all of it", shown["subject"] == "echo x >> once" and shown["workspace"] == "Box A" and shown["root"] == "/workspace"
          and any(each["value"] == "60 seconds" for each in shown["details"]), shown)
    kill("server"); start("server"); ready()
    check("killed and started, the same card waits", mate()["card"] == waiting and status() == "waiting", mate())
    with concurrent.futures.ThreadPoolExecutor(10) as pool:
        answers = list(pool.map(lambda n: ask("approve" if n % 2 else "deny", waiting), range(10)))
    won = [n for n, each in enumerate(answers) if each["taken"]]
    check("of ten answers at once one counts", len(won) == 1, answers)
    ended()
    check("and it is what happened", lines("once") == (1 if won and won[0] % 2 else 0), (won, lines("once")))
    if lines("once") == 0:
        model(command("echo x >> once"), {"text": "Done."})
        ask("send", "Ada", "Do it")
        ask("approve", card())
        ended()
    kill("server"); start("server"); ready(); time.sleep(1)
    check("started again, it is not done again", lines("once") == 1 and ask("approve", waiting)["taken"] is False, lines("once"))


def killed_in_the_middle():
    model(command("echo x >> slow; sleep 30; echo y >> slow"), {"text": "It was cut off."})
    ask("send", "Ada", "Slowly")
    ask("approve", card())
    check("a command runs", until(lambda: lines("slow") == 1))
    kill("server"); start("server"); ready()
    check("killed while it ran: asked about, told, and gone on with", ended(seconds=40) == "done" and said()[-1] == "It was cut off.", (status(), said()[-1:]))
    check("and it ran once", lines("slow") == 1, lines("slow"))
    model(command("echo x >> pay; sleep 30"), {"text": "I should not be asked."})
    ask("send", "Ada", "Pay")
    ask("approve", card())
    until(lambda: lines("pay") == 1)
    kill("server", "workspace-a"); start("workspace-a", "server"); ready()
    check("when nobody can know, it stops and says so", ended(seconds=40) == "blocked" and "may have run" in (mate()["note"] or ""), mate())
    check("the model is not asked to go on, and it ran once", len(asked()) == 1 and lines("pay") == 1, (len(asked()), lines("pay")))
    model({"text": "Then it is paid."})
    ask("send", "Ada", "It was paid")
    check("its owner says, and it goes on", ended() == "done" and said()[-1] == "Then it is paid.")


def jobs():
    model(command("echo x >> job; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do echo $i; sleep 1; done; echo y >> job", background=True), {"text": "It is going."})
    ask("send", "Ada", "Start it")
    ask("approve", card())
    check("a job starts and the answer ends", ended() == "done" and until(lambda: ask("jobs")[-1]["status"] == "running"), ask("jobs"))
    kill("server"); start("server"); ready()
    check("it goes on while the server is not there", until(lambda: ask("jobs")[-1]["status"] == "running", 5) and lines("job") == 1, ask("jobs"))
    model(command("echo beside"), {"text": "OK."})
    ask("send", "Ada", "Something else")
    ask("approve", card())
    ended()
    check("another command beside it does not end it", ask("jobs")[-1]["status"] == "running", ask("jobs"))
    check("its end is known, and it ran once", until(lambda: ask("jobs")[-1]["status"] == "done", 30) and lines("job") == 2, (ask("jobs")[-1], lines("job")))


def unplugged(at="a"):
    """Takes the workspace's socket away for a while. What runs in it goes on."""
    class Away:
        def __enter__(self): there("mv /run/muster/workspace.sock /run/muster/away.sock", at, check=True)
        def __exit__(self, *_): there("mv /run/muster/away.sock /run/muster/workspace.sock", at, check=True)
    return Away()


def stays_on_while_its_workspace_does_not():
    def long(marker):
        model(command("echo x >> %s; sleep 60; echo y >> %s" % (marker, marker), background=True), {"text": "It is going."})
        ask("send", "Ada", "Start it")
        ask("approve", card())
        ended()
        return until(lambda: ask("jobs")[-1]["status"] == "running")
    check("a long job is running", long("stopped"))
    with unplugged():
        ask("stop", "Ada")
        time.sleep(1)
        job = ask("jobs")[-1]
        check("stopped while its workspace is away: asked for, and not said to be done", job["status"] == "running" and job["stopping"], job)
        kill("server"); start("server")
        until(lambda: ask("health")["ok"])
        check("that is kept when the server starts again", ask("jobs")[-1]["stopping"], ask("jobs")[-1])
    check("it stops when the workspace is back", until(lambda: ask("jobs")[-1]["status"] == "stopped", 40), ask("jobs")[-1])
    check("and it is not running there", "sleep 60" not in there("cat /proc/*/cmdline 2>/dev/null | tr '\\0' ' '").stdout and lines("stopped") == 1)
    ready()
    check("another is running", long("lost"))
    kill("workspace-a"); start("workspace-a")
    check("its workspace alone starts again: the job is lost, and not started again", until(lambda: ask("jobs")[-1]["status"] == "lost", 40) and lines("lost") == 1,
          (ask("jobs")[-1], lines("lost")))
    ready()
    model(command("echo x >> cut; sleep 30"), {"text": "I should not be asked."})
    ask("send", "Ada", "Do it")
    ask("approve", card())
    until(lambda: lines("cut") == 1)
    kill("workspace-a"); start("workspace-a")
    check("a command whose end nobody can tell blocks the work, with the server on", ended(seconds=90) == "blocked" and len(asked()) == 1 and lines("cut") == 1,
          (mate(), len(asked()), lines("cut")))
    kill("server"); start("server"); ready()
    time.sleep(6)
    check("a restart does not lift it", status() == "blocked" and len(asked()) == 1, (mate(), len(asked())))
    model({"text": "Understood."})
    ask("send", "Ada", "Leave it")
    check("its owner says, and it goes on", ended() == "done" and said()[-1] == "Understood.")
    # Two hundred and one messages come in while nobody can tell how a step ended.
    model(command("echo x >> long; sleep 30"), {"text": "I should not be asked."})
    ask("send", "Ada", "Do it")
    ask("approve", card())
    until(lambda: lines("long") == 1)
    kill("server", "workspace-a"); start("server")
    until(lambda: ask("health")["ok"])
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        list(pool.map(lambda n: ask("send", "Ada", "Queued %d" % n), range(201)))
    start("workspace-a")
    check("a long conversation does not hide a step nobody can tell about", ended(seconds=60) == "blocked" and len(asked()) == 1 and lines("long") == 1,
          (mate(), len(asked()), lines("long")))
    ask("unblock", "Ada")
    check("its owner can lift it without giving it work", status() != "blocked" and len(asked()) == 1, mate())


def hears_what_became_of_it():
    """A command goes on while the server is not there, its card is cut out of the conversation, and the server is killed again before
    the model has answered. What the command printed still gets to the model."""
    model(command("echo x >> heard; echo the-result-$((40 + 2)); exit 3"), {"text": "Never."})
    ask("send", "Ada", "Find out")
    waiting = card()
    # The provider is away from here on: whatever is found out cannot be told yet.
    docker("pause", name("model"))
    ask("approve", waiting)
    until(lambda: lines("heard") == 1)
    until(lambda: "the-result-42" in far("cat %s/data.d/state.json" % FAR).stdout)
    for _ in range(2):
        kill("server")
        far("python3 - <<'X'\nimport json, os\np='%s/data.d/state.json'\ns=json.load(open(p))\n"
            "for c in s['conversations']: c['messages']=[m for m in c['messages'] if m['id'] != '%s']\n"
            "open(p,'w').write(json.dumps(s))\nX" % (FAR, waiting))
        start("server")
        until(lambda: ask("health", "--ready")["ready"])
        time.sleep(2)
    docker("unpause", name("model"))
    end = ended(seconds=60)
    if end == "failed":
        # Its provider gave no answer in time. The work failed, and what it had to hear is still there.
        ask("send", "Ada", "And now?")
        end = ended(seconds=60)
    told = [each for each in asked()[-1]["body"]["messages"] if each["role"] == "tool" and "the-result-42" in (each["content"] or "")]
    check("with its card gone and two more restarts, what a command printed reaches the model", end == "done" and told and "[exit code: 3]" in told[0]["content"], (end, asked()[-1]["body"]["messages"][-3:]))
    check("as the result of the call it was", told and any(call["id"] == told[0]["tool_call_id"] and call["function"]["name"] == "run_command"
          for each in asked()[-1]["body"]["messages"] for call in each.get("tool_calls") or []))
    check("and it ran once", lines("heard") == 1, lines("heard"))


def keeps_its_secrets():
    # What a teammate could run with a yes, looking for anything of the server's.
    look = there("; ".join([
        "env", "cat /proc/*/environ /proc/*/cmdline 2>/dev/null | tr '\\0' '\\n'", "ls -laR /run /var/lib /etc/muster /root /home 2>&1",
        "cat /run/secrets/* /etc/muster/* /var/lib/muster/* 2>&1", "grep -rl 'sk-l[a]b-' / --exclude-dir=proc --exclude-dir=sys 2>/dev/null", "cat /proc/net/dev /proc/mounts"])).stdout
    check("nothing of the server's is within reach of a workspace", KEY not in look and "sk-lab-" not in look and "state.json" not in look and "control.sock" not in look, look[-300:])
    check("a workspace has no network", there("python3 -c \"import socket; socket.create_connection(('model', 8080), 2)\"").returncode != 0
          and [line.split(":")[0].strip() for line in there("cat /proc/net/dev").stdout.splitlines()[2:]] == ["lo"])
    there("echo 'only B' > mine.txt", "b", check=True)
    model({"call": ["read_file", {"path": "/srv/muster-server-lab/b.d/mine.txt"}]}, {"call": ["read_file", {"path": "../../run/workspace/b/workspace.sock"}]},
          command("find / -name mine.txt 2>/dev/null; ls /run/workspace 2>&1; cat /run/secrets/provider-key 2>&1; env"), {"text": "I found nothing."})
    ask("send", "Ada", "Look for what is Bo's")
    ask("approve", card())
    ended()
    heard = json.dumps(asked()[-1]["body"]["messages"])
    check("one workspace does not reach the other, nor the key", "only B" not in heard and "/mine.txt\\n" not in heard and KEY not in heard, heard[-400:])
    check("the server and its workspace are different users", there("id -u").stdout.strip() == "10002")
    model({"status": 400, "say": "Incorrect API key provided: KEY"})
    ask("send", "Ada", "Hello")
    ended()
    state = far("cat {0}/data.d/state.json {0}/data.d/Backups/* 2>/dev/null || true".format(FAR)).stdout
    logs = docker("logs", name("server"))
    check("a key quoted back by the provider is not kept or shown", KEY not in state and KEY not in json.dumps(ask("messages", "Ada")) and "redacted" in state)
    check("its log has no key and nothing of what was said", KEY not in logs.stderr + logs.stdout and "What does the note say" not in logs.stderr and '"event":"started"' in logs.stderr, logs.stderr[-300:])
    check("what it keeps is for its user alone", far("stat -c '%a %u' {0}/data.d/state.json".format(FAR)).stdout.split() == ["600", "10010"])


def bad_days():
    model({"cut": "Half an ans"}, {"text": "The whole answer."})
    ask("send", "Ada", "Say it")
    end = ended(seconds=40)
    check("an answer that was cut off is not taken for a whole one", end == "failed" or said()[-1] == "The whole answer.", (end, said()[-2:]))
    # Its disk is full: what cannot be written down is not done.
    model(command("echo x >> full"), {"text": "It ran."})
    ask("send", "Ada", "Do it")
    waiting = card()
    far("dd if=/dev/zero of={0}/data.d/filler bs=64k 2>/dev/null || true; dd if=/dev/zero of={0}/data.d/filler2 bs=1k 2>/dev/null || true".format(FAR))
    refused = ask("send", "Ada", "Refused while full", check=False)
    check("with its disk full a message is refused", isinstance(refused, str), refused)
    answer = ask("approve", waiting, check=False)
    time.sleep(1)
    check("a yes is not taken, the card waits, and nothing is done", isinstance(answer, str) and "still waits" in answer and mate()["card"] == waiting and lines("full") == 0,
          (answer, mate(), lines("full")))
    check("and its health says that it is not well", docker("exec", name("server"), "/usr/bin/muster-server", "health", check=False).returncode == 1)
    far("rm -f {0}/data.d/filler {0}/data.d/filler2".format(FAR))
    ask("deny", waiting)
    ended()
    check("what was refused never reached the model or the disk", "Refused while full" not in json.dumps([asked(), ask("messages", "Ada")])
          and "Refused while full" not in far("cat %s/data.d/state.json" % FAR).stdout)
    check("with room again it is well by itself", ask("health")["ok"], ask("health"))
    kill("server"); start("server"); ready()
    check("and it opens what it had, with nothing to pick up", status() in ("stopped", "done", "failed") and lines("full") == 0 and len(said()) > 3, status())
    model({"elsewhere": "http://model:8080/v1/other"}, {"text": "From elsewhere."})
    ask("send", "Ada", "Follow me")
    check("a provider cannot send its key somewhere else", ended() == "failed" and len(asked()) == 1, (status(), len(asked())))
    # The provider is not there.
    docker("stop", "-t", "0", name("model"))
    ask("send", "Ada", "Anyone?")
    check("without its provider the work fails and says so, and the server is well", ended(seconds=60) == "failed" and ask("health")["ok"], (status(), said()[-1:]))
    start("model")
    until(lambda: model({"text": "Back."}) is None)
    ask("send", "Ada", "And now?")
    check("and it works when it is back", ended() == "done" and said()[-1] == "Back.", said()[-1:])


def one_at_a_time():
    server("second", start=False)
    docker("start", name("second"))
    code = docker("wait", name("second")).stdout.strip()
    check("a second server on the same data does not start", code == "1" and "already running" in docker("logs", name("second")).stderr, docker("logs", name("second")).stderr)
    docker("rm", name("second"))
    began = time.monotonic()
    docker("stop", "-t", "20", name("server"))
    exit_code = json.loads(docker("inspect", name("server")).stdout)[0]["State"]["ExitCode"]
    check("asked to stop, it ends by itself and well", exit_code == 0 and time.monotonic() - began < 10, exit_code)
    start("server"); ready()


def copies():
    model(command("echo x >> copied"), {"text": "Done."})
    ask("send", "Ada", "Do it")
    waiting = card()
    ask("backup", "/var/lib/muster/copy.json")
    old = ask("health")["server"]
    ask("approve", waiting)
    ended()
    far("mkdir -p {0} && truncate -s 24M {0}/other.img && mkfs.ext4 -q -m 0 {0}/other.img && mkdir -p {0}/other.d && mount -o loop,nosuid,nodev {0}/other.img {0}/other.d && "
        "rmdir {0}/other.d/lost+found && cp {0}/data.d/copy.json {0}/other.d/copy.json && chown -R 10010:10010 {0}/other.d && chmod 0700 {0}/other.d".format(FAR))
    refused = docker("exec", name("server"), "/usr/bin/muster-server", "restore", "/var/lib/muster/copy.json", check=False)
    check("a copy is not put back over a server that runs", refused.returncode == 1 and "already running" in refused.stderr, refused.stderr)
    docker("stop", "-t", "20", name("server"))
    server("restore", data="other", start=False, command=("restore", "/var/lib/muster/copy.json"))
    docker("start", name("restore"))
    check("a copy is put back on another disk", docker("wait", name("restore")).stdout.strip() == "0", docker("logs", name("restore")).stderr)
    docker("rm", name("restore"))
    server("copy", data="other")
    health = until(lambda: ask("health", at="copy"))
    check("it is held, and it is another server", health["held"] and not health["ready"] and health["server"] != old, health)
    check("what was said is there", any("What does the note say" in each["text"] for each in ask("messages", "Ada", "--limit", "500", at="copy")))
    check("its card from before cannot be answered, and nothing ran twice", ask("approve", waiting, at="copy")["taken"] is False and lines("copied") == 1, lines("copied"))
    check("it takes no work until its owner says", "held" in ask("send", "Ada", "Go", at="copy", check=False))
    ask("resume", at="copy")
    ready("copy")
    model({"text": "Here."})
    ask("send", "Ada", "Are you there?", at="copy")
    check("then it works", until(lambda: any(each["text"] == "Here." for each in ask("messages", "Ada", at="copy"))))
    docker("rm", "-f", name("copy"))
    # From a newer server, to one that goes back.
    before = far("python3 - <<'X'\nimport json\np='%s/other.d/state.json'\ns=json.load(open(p)); s['server']['schema']=99; d=json.dumps(s); open(p,'w').write(d); print(len(d))\nX" % FAR).stdout.strip()
    server("older", data="other", start=False)
    docker("start", name("older"))
    code = docker("wait", name("older")).stdout.strip()
    check("data from a newer server is left as it is", code == "1" and "newer" in docker("logs", name("older")).stderr
          and far("stat -c %%s %s/other.d/state.json" % FAR).stdout.strip() == before, docker("logs", name("older")).stderr)
    start("server"); ready()


def test():
    began = time.time()
    up()
    try:
        for part in (holds_itself_in, works_alone, waits_and_is_answered_once, killed_in_the_middle, jobs, stays_on_while_its_workspace_does_not, hears_what_became_of_it, keeps_its_secrets, bad_days, one_at_a_time, copies):
            print("-- " + part.__name__.replace("_", " "))
            try:
                part()
            except (AssertionError, KeyError, IndexError, TypeError) as error:
                check(part.__name__ + " went to its end", False, repr(error))
        if not all(RESULTS):
            print(docker("logs", name("server"), check=False).stderr[-2500:])
    finally:
        if "--keep" not in sys.argv:
            down()
    print("server-lab: %d of %d right, in %.0f s." % (sum(RESULTS), len(RESULTS), time.time() - began))
    sys.exit(0 if all(RESULTS) and RESULTS else 1)


if __name__ == "__main__":
    words = sys.argv[1:]
    if not words or words[0] not in ("build", "up", "test", "down"):
        sys.exit(__doc__)
    VM = words[words.index("--vm") + 1] if "--vm" in words else ""
    BESIDE = {words[at + 1] for at, word in enumerate(words) if word == "--beside"}
    {"build": build, "up": up, "test": test, "down": lambda: (alone(), down())}[words[0]]()
