#!/usr/bin/env python3
"""The far end of a remote workspace (ADR 0076). Python's standard library only.

  workspace.py serve   runs beside the files, in a container with no network. It answers requests on
                       a Unix socket and is the only thing there that acts.
  workspace.py scan    looks through the files for `serve`, in a process of its own that can be ended.
  workspace.py relay   runs in the container that has the SSH server, as its forced command. It
                       copies bytes to that socket and understands none of them.

One connection carries one request and one answer, each a 4-byte big-endian length and that much
JSON. The client keeps its side open until it has the answer: when it goes away, what it asked for is
stopped. The root and the environment are fixed when the container starts, never by a request. A request
says which ones it was meant for, and one meant for others is refused before anything is done.

A job is a command that goes on by itself after its request, for a server that starts and stops while it runs. Starting
one is a step.

What changes something is a step, with an id. A step is done once: the same id again is refused, and
`status` says how it went. Asking about one that never came calls it off, so the answer stays true if it
comes late. All of this is in memory: `boot` names this run of `serve`, a request has to carry it, and
after a restart nobody here knows what the one before did.
"""
import errno
import collections
import hashlib
import json
import os
import re
import select
import signal
import socket
import socketserver
import stat
import struct
import subprocess
import sys
import threading
import time
import uuid

# 2: a request has to carry the root. 3: and the boot, and steps are kept and can be asked about. Raised
# so that neither side takes the other's silence for a yes.
VERSION = 3
MAX_FRAME = 8 * 1024 * 1024
MAX_FILE = 2 * 1024 * 1024
MAX_OUTPUT = 1_000_000
MAX_ENTRIES = 5_000
MAX_LINKS = 40
MAX_SECONDS = 600
MAX_STEPS = 20_000
MAX_KEPT = 8 * 1024 * 1024
MAX_SCANNED = 20_000
# Jobs: work that goes on by itself after the request that started it.
MAX_JOBS = 3
MAX_ENDED = 20
MAX_JOB_SECONDS = 2 * 60 * 60
SCAN_SECONDS = 20
# What tools make or download, not what people write.
GENERATED = {".build", "node_modules", "build", "dist", "DerivedData", "Pods", "target", "vendor", "__pycache__", "coverage"}
READS = ("list", "find", "search", "read", "git")
STEPS = ("write", "remove", "command", "start")
JOBS = ("job", "endjob")
SOCKET = "/run/muster/workspace.sock"


class Refused(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


# --- Paths


def locate(root_fd, root, path, make=False):
    """Walks `path` below the root one name at a time, each opened from the folder before it and
    never through a link, so nothing swapped in between can lead outside. Links are read and walked by
    the same rules. Returns the folder's descriptor, the last name in it (None for a folder reached by
    `.` or `..`), and the names walked."""
    if not isinstance(path, str) or "\0" in path:
        raise Refused("path", "That is not a path.")
    folders, names, links = [os.dup(root_fd)], [], 0

    def start(where):
        """An absolute path counts only when it names something in the workspace."""
        if not where.startswith("/"):
            return where
        if where != root and not where.startswith(root + "/"):
            raise Refused("outside", "The path is outside the workspace.")
        while len(folders) > 1:
            os.close(folders.pop())
        names.clear()
        return where[len(root):]

    try:
        todo = start(path).split("/")[::-1]
        while todo:
            part = todo.pop()
            if part in ("", "."):
                continue
            if part == "..":
                if len(folders) == 1:
                    raise Refused("outside", "The path is outside the workspace.")
                os.close(folders.pop())
                names.pop()
                continue
            try:
                mode = os.stat(part, dir_fd=folders[-1], follow_symlinks=False).st_mode
            except FileNotFoundError:
                mode = None
            if mode is not None and stat.S_ISLNK(mode):
                links += 1
                if links > MAX_LINKS:
                    raise Refused("path", "Too many links.")
                todo += start(os.readlink(part, dir_fd=folders[-1])).split("/")[::-1]
                continue
            if all(rest in ("", ".") for rest in todo):
                return folders.pop(), part, names + [part]
            if mode is None:
                if not make:
                    raise Refused("missing", "There is no such file.")
                try:
                    os.mkdir(part, 0o755, dir_fd=folders[-1])
                except FileExistsError:
                    pass
            folders.append(os.open(
                part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=folders[-1]))
            names.append(part)
        return folders.pop(), None, names
    finally:
        for fd in folders:
            os.close(fd)


# --- Where this runs


def _text(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as file:
            return file.read().strip()
    except OSError:
        return None


def _limit(name):
    value = _text("/sys/fs/cgroup/" + name)
    return int(value) if value and value.isdigit() else None


def isolation(root, disk_limit):
    """What the kernel says about this process. Whatever cannot be read is None, which is a problem:
    not knowing is not being isolated."""
    status = dict(line.split(":", 1) for line in (_text("/proc/self/status") or "").splitlines() if ":" in line)
    number = lambda key, base=10: int(status[key].split()[0], base) if key in status else None
    capabilities = [number(key, 16) for key in ("CapInh", "CapPrm", "CapEff", "CapBnd", "CapAmb")]
    quota = (_text("/sys/fs/cgroup/cpu.max") or "").split()
    try:
        # Some kernels put tunnels in every container. They are down, and only a capability brings one up.
        interfaces = sorted(name for name in os.listdir("/sys/class/net")
                            if int(_text("/sys/class/net/%s/flags" % name) or "1", 16) & 1)
    except (OSError, ValueError):
        interfaces = None
    virtual = {"proc", "sysfs", "tmpfs", "devpts", "mqueue", "cgroup2", "cgroup", "devtmpfs"}
    mounts = _text("/proc/self/mountinfo")
    writable = None
    if mounts is not None:
        writable = []
        # Folders in memory count against its memory. Anything else it can write to is the host's disk.
        for line in mounts.splitlines():
            before, _, after = line.partition(" - ")
            fields = before.split()
            if "rw" in fields[5].split(",") and after.split()[0] not in virtual:
                writable.append(fields[4])
        writable = sorted(set(writable) - {root})
    disk = os.statvfs(root)
    return {
        "uid": os.getuid(),
        "noNewPrivileges": status.get("NoNewPrivs", "").strip() == "1" if status else None,
        "capabilities": None if None in capabilities else sum(capabilities),
        "seccomp": number("Seccomp"),
        "rootReadOnly": bool(os.statvfs("/").f_flag & os.ST_RDONLY),
        "memoryMax": _limit("memory.max"),
        "processesMax": _limit("pids.max"),
        "cpuMax": int(quota[0]) / int(quota[1]) if len(quota) == 2 and quota[0].isdigit() else None,
        "diskMax": disk_limit if disk_limit and disk.f_blocks * disk.f_frsize <= disk_limit else None,
        "interfaces": interfaces,
        "otherWritableMounts": writable,
    }


def is_isolated(facts):
    return (
        facts["uid"] != 0 and facts["noNewPrivileges"] is True and facts["capabilities"] == 0
        and facts["seccomp"] == 2 and facts["rootReadOnly"] is True
        and all(facts[key] is not None for key in ("memoryMax", "processesMax", "cpuMax", "diskMax"))
        and facts["interfaces"] == ["lo"] and facts["otherWritableMounts"] == [])


# --- What it does


class Workspace:
    def __init__(self, root, environment, facts, isolated, sole=False):
        self.root = os.path.realpath(root)
        self.fd = os.open(self.root, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
        self.environment = environment
        self.facts = facts
        self.isolated = isolated
        # True only in a container of its own: then every process here but these is a leftover.
        self.sole = sole
        # Held by whatever starts a process or changes a file, so none of them sees another halfway.
        self.running = threading.Lock()
        self.boot = str(uuid.uuid4())
        self.book = threading.Lock()
        self.steps = collections.OrderedDict()
        self.kept = 0
        self.jobs = collections.OrderedDict()

    def answer(self, request, client=None):
        reply = {"v": VERSION, "id": None, "environment": self.environment, "root": self.root, "ok": False}
        try:
            if (not isinstance(request, dict) or type(request.get("v")) is not int or request["v"] != VERSION
                    or not all(isinstance(request.get(key), str) for key in ("id", "environment", "root"))):
                raise Refused("protocol", "This is not a request this workspace understands.")
            reply["id"] = request["id"][:64]
            # Before anything else. These only say what the person's Muster believes; what is used is ours.
            if request["environment"] != self.environment:
                raise Refused("environment", "This is another workspace.")
            if request["root"] != self.root:
                raise Refused("root", "This workspace is in another folder.")
            operation = request.get("op")
            if operation == "hello":
                result = {"isolation": self.facts, "boot": self.boot}
            elif not self.isolated:
                raise Refused("isolation", "This workspace is not isolated, so it does nothing.")
            elif not isinstance(request.get("boot"), str) or request["boot"] != self.boot:
                raise Refused("restarted", "This workspace started again since you connected.")
            elif operation == "status":
                result = self.status(request)
            elif operation in READS or operation in JOBS:
                result = getattr(self, operation)(request, client)
            elif operation in STEPS:
                return {**reply, **self.step(request, client)}
            else:
                raise Refused("operation", "This workspace does not do that.")
            reply.update(ok=True, result=result)
        except Exception as error:
            reply["error"] = self._problem(error)
        return reply

    @staticmethod
    def _problem(error):
        if isinstance(error, Refused):
            return {"code": error.code, "message": str(error)}
        if isinstance(error, OSError):
            code = {errno.ENOENT: "missing", errno.ELOOP: "outside", errno.ENOTDIR: "path"}.get(error.errno, "system")
            return {"code": code, "message": os.strerror(error.errno) if error.errno else "It failed."}
        return {"code": "internal", "message": "It failed."}

    # Steps

    def step(self, request, client):
        """Does a step that has not been seen, and keeps how it went before saying it."""
        name = request["id"]
        if not re.fullmatch(r"[0-9A-Fa-f-]{36}", name):
            raise Refused("protocol", "A step needs an id of its own.")
        with self.book:
            if name in self.steps:
                called_off = self.steps[name]["state"] == "never"
                raise Refused("repeated", "It was called off before it came." if called_off else "This step was already taken.")
            if len(self.steps) >= MAX_STEPS:
                raise Refused("full", "This workspace has to be started again before it takes more steps.")
            self.steps[name] = {"state": "running"}
        try:
            answer = {"ok": True, "result": getattr(self, request["op"])(request, client)}
        except Exception as error:
            answer = {"ok": False, "error": self._problem(error)}
        size = len(json.dumps(answer))
        with self.book:
            self.steps[name] = {"state": "done", "answer": answer, "size": size}
            self.kept += size
            # The oldest answers go first; that they were taken is never forgotten.
            for old in self.steps.values():
                if self.kept <= MAX_KEPT:
                    break
                if old.get("answer") is not None and old is not self.steps[name]:
                    self.kept -= old["size"]
                    old["answer"] = None
        return answer

    def status(self, request):
        name = request.get("step")
        if not isinstance(name, str) or not re.fullmatch(r"[0-9A-Fa-f-]{36}", name):
            raise Refused("protocol", "Say which step.")
        with self.book:
            known = self.steps.setdefault(name, {"state": "never"})
            return {"state": known["state"], "answer": known.get("answer")}

    # Reading

    def list(self, request, client=None):
        folder, name, _ = locate(self.fd, self.root, request.get("path", ""))
        try:
            if name is not None:
                inner = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=folder)
                os.close(folder)
                folder = inner
            found = sorted(os.listdir(folder))
            entries = []
            for entry in found[:MAX_ENTRIES]:
                try:
                    info = os.stat(entry, dir_fd=folder, follow_symlinks=False)
                    entry.encode("utf-8")
                except (FileNotFoundError, UnicodeEncodeError):
                    continue
                kind = "folder" if stat.S_ISDIR(info.st_mode) else "link" if stat.S_ISLNK(info.st_mode) else "file"
                entries.append({"name": entry, "kind": kind, "size": info.st_size})
            return {"entries": entries, "cut": len(found) > MAX_ENTRIES}
        finally:
            os.close(folder)

    def _open(self, folder, name):
        """A regular file in `folder`, or a refusal: never a link, a pipe or a device."""
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=folder)
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            os.close(fd)
            raise Refused("path", "That is not a file.")
        if info.st_size > MAX_FILE:
            os.close(fd)
            raise Refused("large", "The file is too large to read at once.")
        return fd, info

    def read(self, request, client=None):
        folder, name, _ = locate(self.fd, self.root, request.get("path"))
        try:
            if name is None:
                raise Refused("path", "That is a folder.")
            fd, _ = self._open(folder, name)
            with os.fdopen(fd, "rb") as file:
                data = file.read(MAX_FILE + 1)
        finally:
            os.close(folder)
        try:
            return {"text": data.decode("utf-8"), "version": hashlib.sha256(data).hexdigest()}
        except UnicodeDecodeError:
            raise Refused("text", "That is not a text file.")

    def find(self, request, client=None):
        return self._scan(request, client, ("pattern", "path", "limit"))

    def search(self, request, client=None):
        if not isinstance(request.get("pattern"), str) or not request["pattern"].strip():
            raise Refused("protocol", "There is nothing to search for.")
        return self._scan(request, client, ("pattern", "path", "glob", "filesOnly", "context", "limit"))

    def _scan(self, request, client, fields):
        """In a process of its own: a pattern can take for ever, and only a process can be ended."""
        asked = json.dumps({"root": self.root, "op": request["op"], **{key: request.get(key) for key in fields}})
        done = self._alone(lambda: self._run(
            [sys.executable, "-I", "-B", os.path.abspath(__file__), "scan"], time.monotonic() + SCAN_SECONDS, client, asked))
        if done["ended"] != "exit":
            raise Refused("slow", "Looking took too long. Narrow it to a folder or a simpler pattern.")
        try:
            answer = json.loads(done["output"])
        except ValueError:
            raise Refused("internal", "It failed.")
        if "refused" in answer:
            raise Refused(*answer["refused"])
        return answer

    def git(self, request, client=None):
        """Reads the repository. Nothing its own configuration names is run by `git` itself."""
        show, ref, limit = request.get("show"), request.get("ref"), request.get("limit")
        if show not in ("status", "diff", "log", "show", "branches"):
            raise Refused("protocol", "Git can show status, diff, log, show or branches.")
        if ref is not None and (not isinstance(ref, str) or not re.fullmatch(r"[^\s\x00-\x20\x7f-][^\s\x00-\x20\x7f]{0,199}", ref)):
            raise Refused("protocol", "That is not a git ref.")
        scope = []
        if request.get("path"):
            folder, _, names = locate(self.fd, self.root, request["path"])
            os.close(folder)
            scope = ["--", "/".join(names)] if names else []
        if not os.path.lexists(os.path.join(self.root, ".git")):
            return {"text": "This project is not a git repository."}
        count = str(min(max(limit, 1), 100)) if isinstance(limit, int) and not isinstance(limit, bool) else "20"
        target = [ref] if ref else []

        def ask(*arguments):
            done = self._run(["/usr/bin/git", "--no-pager", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
                              "-c", "color.ui=never", "-c", "log.showSignature=false", *arguments], time.monotonic() + 15, client, None, {
                "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "GIT_LITERAL_PATHSPECS": "1",
                "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"})
            if done["ended"] != "exit":
                raise Refused("slow", "Git took too long.")
            return done["exitCode"], done["output"]

        def read():
            safe = ["--no-ext-diff", "--no-textconv"]
            if show == "status":
                return ask("status", "--short", "--branch", *scope)
            if show == "branches":
                return ask("branch", "-vv", "--sort=-committerdate")
            if show == "log":
                return ask("log", "-n", count, "--date=short", "--format=%h %ad %an: %s", *target, *scope)
            if show == "show":
                return ask("show", *safe, "--stat", "--patch", *(target or ["HEAD"]), *scope)
            code, short = ask("diff", *safe, *(target or ["HEAD"]), "--stat", *scope)
            if code != 0 and not ref:
                # No commit yet: everything is new.
                return ask("diff", *safe, *scope)
            if code != 0 or not short:
                return code, short or "No changes."
            return code, short + "\n" + ask("diff", *safe, *(target or ["HEAD"]), *scope)[1]

        code, text = self._alone(read)
        if code != 0:
            raise Refused("git", (text.strip() or "Git failed.")[:300])
        return {"text": text.strip() or "Nothing to show."}

    # Changing

    def _alone(self, work):
        if not self.running.acquire(blocking=False):
            raise Refused("busy", "Something else is running here.")
        try:
            return work()
        finally:
            if self.sole:
                self._sweep()
            self.running.release()

    def _now(self, folder, name):
        """The version of the file as it is, or None when there is none, and its permissions."""
        try:
            fd, info = self._open(folder, name)
        except FileNotFoundError:
            return None, 0o644
        with os.fdopen(fd, "rb") as file:
            return hashlib.sha256(file.read()).hexdigest(), stat.S_IMODE(info.st_mode) & 0o777

    def _target(self, request, make):
        """Where a change goes, only if the file is still the one it was made for. `expect` is its version,
        or null for a file that must not be there."""
        if "expect" not in request or not (request["expect"] is None or isinstance(request["expect"], str)):
            raise Refused("protocol", "Say which version this changes.")
        folder, name, names = locate(self.fd, self.root, request.get("path"), make=make)
        try:
            if name is None:
                raise Refused("path", "That is a folder.")
            if any(part.lower() == ".git" for part in names):
                raise Refused("protected", "Only git itself may change what is in .git.")
            now, mode = self._now(folder, name)
            if now != request["expect"]:
                raise Refused("changed", "The file changed since it was read. Read it again." if request["expect"]
                              else "There is already a file there. Read it first.")
            return folder, name, mode
        except BaseException:
            os.close(folder)
            raise

    def remove(self, request, client=None):
        def work():
            if request.get("expect") is None:
                raise Refused("protocol", "Say which version this removes.")
            folder, name, _ = self._target(request, make=False)
            try:
                os.unlink(name, dir_fd=folder)
            finally:
                os.close(folder)
            return {"removed": True}
        return self._alone(work)

    def write(self, request, client=None):
        return self._alone(lambda: self._write(request))

    def _write(self, request):
        content = request.get("content")
        if not isinstance(content, str):
            raise Refused("protocol", "There is nothing to write.")
        data = content.encode("utf-8")
        if len(data) > MAX_FILE:
            raise Refused("large", "That is too much to write at once.")
        folder, name, mode = self._target(request, make=True)
        try:
            # A new file put in place of the old one: a link swapped in meanwhile is replaced, not followed.
            draft = ".muster-%s" % os.urandom(8).hex()
            fd = os.open(draft, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=folder)
            try:
                with os.fdopen(fd, "wb") as file:
                    file.write(data)
                    file.flush()
                    os.fchmod(file.fileno(), mode)
                    os.fsync(file.fileno())
                os.replace(draft, name, src_dir_fd=folder, dst_dir_fd=folder)
            except BaseException:
                try:
                    os.unlink(draft, dir_fd=folder)
                except FileNotFoundError:
                    pass
                raise
        finally:
            os.close(folder)
        return {"bytes": len(data), "version": hashlib.sha256(data).hexdigest()}

    def command(self, request, client=None):
        line, seconds = request.get("command"), request.get("timeout", 60)
        if not isinstance(line, str) or not line.strip() or "\0" in line:
            raise Refused("protocol", "There is no command.")
        if isinstance(seconds, bool) or not isinstance(seconds, (int, float)) or not 0 < seconds <= MAX_SECONDS:
            raise Refused("protocol", "The time limit is not one this workspace takes.")
        return self._alone(lambda: self._run(["/bin/sh", "-c", line], time.monotonic() + seconds, client))

    # Jobs

    def start(self, request, client=None):
        """Starts a command that goes on without whoever asked. It is a step like any other: its id is the job's,
        so it is started once."""
        line = request.get("command")
        if not isinstance(line, str) or not line.strip() or "\0" in line:
            raise Refused("protocol", "There is no command.")
        with self.book:
            if sum(job.ended is None for job in self.jobs.values()) >= MAX_JOBS:
                raise Refused("full", "%d jobs are running here, the most there can be." % MAX_JOBS)
            job = self.jobs[request["id"]] = Job(self._open_process(["/bin/sh", "-c", line]))
            ended = [name for name, each in self.jobs.items() if each.ended is not None]
            for name in ended[:-MAX_ENDED]:
                del self.jobs[name]
        threading.Thread(target=self._watch, args=(job,), daemon=True).start()
        return {"started": True}

    def job(self, request, client=None):
        """How a job is and what it wrote after `since`, a count of bytes from its start."""
        return self._named(request).told(request.get("since"))

    def endjob(self, request, client=None):
        """Ends a job. Asking again changes nothing."""
        job = self._named(request)
        job.stop("stopped")
        job.over.wait(5)
        return job.told(None)

    def _named(self, request):
        with self.book:
            job = self.jobs.get(request.get("step"))
        if job is None:
            raise Refused("missing", "There is no such job here.")
        return job

    def _watch(self, job):
        job.follow(time.monotonic() + MAX_JOB_SECONDS)
        if self.sole:
            with self.running:
                self._sweep()

    def _open_process(self, arguments, input=None, environment={}):
        return subprocess.Popen(
            arguments, cwd=self.root, stdin=subprocess.PIPE if input else subprocess.DEVNULL, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, start_new_session=True,
            env={"PATH": "/usr/local/bin:/usr/bin:/bin", "HOME": "/tmp", "TMPDIR": "/tmp", "LANG": "C.UTF-8", **environment})

    def _run(self, arguments, deadline, client, input=None, environment={}):
        process = self._open_process(arguments, input, environment)
        if input:
            try:
                process.stdin.write(input.encode("utf-8"))
                process.stdin.close()
            except BrokenPipeError:
                pass
        out, kept, cut, end = process.stdout.fileno(), bytearray(), False, None
        ended_at = None
        try:
            while True:
                now = time.monotonic()
                if ended_at is None and process.poll() is not None:
                    ended_at = now
                    self._kill(process)
                # What it left behind may hold the pipe open; its own output is in by then.
                if ended_at is not None and now - ended_at > 0.5:
                    break
                if ended_at is None and now >= deadline:
                    end = "timeout"
                    break
                watched = [out] + ([client] if client is not None else [])
                ready, _, _ = select.select(watched, [], [], 0.05)
                # Nothing more is expected from the client, so any word from it means it is gone.
                if client is not None and client in ready:
                    end = "stopped"
                    break
                if out in ready:
                    data = os.read(out, 65536)
                    if not data:
                        if process.poll() is None and now < deadline:
                            time.sleep(0.01)
                            continue
                        break
                    room = MAX_OUTPUT - len(kept)
                    kept += data[:room]
                    cut = cut or len(data) > room
        finally:
            self._kill(process)
            process.stdout.close()
            process.wait()
        return {
            "output": kept.decode("utf-8", "replace"), "cut": cut,
            "exitCode": process.returncode if end is None else None, "ended": end or "exit"}

    @staticmethod
    def _kill(process):
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass

    def _sweep(self):
        """A command may leave processes in a session of their own. Nothing outlives its command."""
        spared = {1, os.getpid(), os.getppid()}
        # A job stays in the session it was started in. What leaves it is a leftover like any other.
        sessions = {job.process.pid for job in list(self.jobs.values()) if job.ended is None}
        for _ in range(20):
            left = [int(name) for name in os.listdir("/proc") if name.isdigit() and int(name) not in spared]
            told = {pid: (_text("/proc/%d/stat" % pid) or ") Z 0 0 0").rsplit(") ", 1)[-1].split() for pid in left}
            left = [pid for pid in left if told[pid][0] != "Z" and int(told[pid][3]) not in sessions]
            if not left:
                return
            for pid in left:
                try:
                    os.kill(pid, signal.SIGKILL)
                except (ProcessLookupError, PermissionError):
                    pass
            time.sleep(0.02)


class Job:
    """A command that goes on by itself, and the last of what it wrote."""

    def __init__(self, process):
        self.process = process
        self.lock = threading.Lock()
        self.kept = bytearray()
        # How many bytes came before the ones that are kept.
        self.before = 0
        self.ending = None
        self.ended = None
        self.code = None
        self.over = threading.Event()

    def follow(self, deadline):
        out, gone = self.process.stdout.fileno(), None
        try:
            while True:
                now = time.monotonic()
                if gone is None and self.process.poll() is not None:
                    gone = now
                    Workspace._kill(self.process)
                if gone is not None and now - gone > 0.5:
                    break
                if gone is None and now >= deadline:
                    self.stop("timeout")
                if out in select.select([out], [], [], 0.05)[0]:
                    data = os.read(out, 65536)
                    if not data:
                        if gone is not None:
                            break
                        time.sleep(0.05)
                        continue
                    with self.lock:
                        self.kept += data
                        extra = len(self.kept) - MAX_OUTPUT
                        if extra > 0:
                            del self.kept[:extra]
                            self.before += extra
        finally:
            Workspace._kill(self.process)
            self.process.stdout.close()
            self.process.wait()
            with self.lock:
                self.ended = self.ending or "exit"
                self.code = self.process.returncode if self.ending is None else None
            self.over.set()

    def stop(self, why):
        with self.lock:
            if self.ended is None and self.ending is None and self.process.poll() is None:
                self.ending = why
                Workspace._kill(self.process)

    def told(self, since):
        since = since if isinstance(since, int) and not isinstance(since, bool) and since >= 0 else 0
        with self.lock:
            end = self.before + len(self.kept)
            at = min(max(since, self.before), end)
            return {
                "state": "running" if self.ended is None else "ended", "ended": self.ended, "exitCode": self.code,
                "output": bytes(self.kept[at - self.before:]).decode("utf-8", "replace"), "cursor": end, "cut": at > since}


# --- Looking through the files


def glob(pattern):
    """`*` stops at a slash, `**` does not. Matched against the name, or the path if it has a slash."""
    out, at = "", 0
    while at < len(pattern):
        if pattern.startswith("**/", at):
            out, at = out + "(?:.*/)?", at + 3
        elif pattern.startswith("**", at):
            out, at = out + ".*", at + 2
        else:
            out += {"*": "[^/]*", "?": "[^/]"}.get(pattern[at], re.escape(pattern[at]))
            at += 1
    whole = re.compile("(?s)" + out + r"\Z", re.IGNORECASE)
    return lambda path: whole.match(path if "/" in pattern else path.rsplit("/", 1)[-1]) is not None


def scan(request):
    root = request["root"]
    root_fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    folder, name, names = locate(root_fd, root, request.get("path") or "")
    if name is not None:
        folder = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=folder)
    start = "/".join(names) + "/" if names else ""
    limit = request.get("limit")
    limit = min(max(limit, 1), 1000) if isinstance(limit, int) else 100
    wanted = request.get("glob") if request["op"] == "search" else request.get("pattern")
    # To the letter: the person approved this pattern, so it is not trimmed or guessed at here.
    fits = glob(wanted) if isinstance(wanted, str) and wanted else lambda path: True

    def files():
        seen = 0
        # Links are neither followed nor listed: what is behind one may not be the workspace.
        for top, folders, found, fd in os.fwalk(".", dir_fd=folder, follow_symlinks=False):
            folders[:] = sorted(each for each in folders if not each.startswith(".") and each not in GENERATED)
            for each in sorted(found):
                if each.startswith(".") or not stat.S_ISREG(os.stat(each, dir_fd=fd, follow_symlinks=False).st_mode):
                    continue
                seen += 1
                if seen > MAX_SCANNED:
                    return
                path = start + os.path.normpath(os.path.join(top, each))
                if fits(path):
                    yield path, each, fd

    lines, cut = [], False
    if request["op"] == "find":
        for path, _, _ in files():
            if len(lines) == limit:
                cut = True
                break
            lines.append(path)
        return {"lines": lines, "cut": cut}
    try:
        pattern = re.compile(request["pattern"], re.IGNORECASE)
    except re.error:
        pattern = re.compile(re.escape(request["pattern"]), re.IGNORECASE)
    context = min(max(request.get("context") or 0, 0), 5)
    for path, each, fd in files():
        try:
            with os.fdopen(os.open(each, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd), "rb") as file:
                text = file.read(1_000_001)
            text = text.decode("utf-8").split("\n") if len(text) <= 1_000_000 else []
        except (OSError, UnicodeDecodeError):
            continue
        for number, line in enumerate(text):
            if not pattern.search(line):
                continue
            near = [] if request.get("filesOnly") else range(max(0, number - context), min(len(text), number + context + 1))
            for row in near:
                mark = ":" if row == number else "-"
                shown = text[row].strip()
                lines.append("%s%s%d%s %s" % (path, mark, row + 1, mark, shown[:200] + ("…" if len(shown) > 200 else "")))
            if request.get("filesOnly"):
                lines.append(path)
            if len(lines) >= limit:
                return {"lines": lines[:limit], "cut": True}
            if request.get("filesOnly"):
                break
    return {"lines": lines, "cut": False}


# --- The wire


def receive(connection):
    def exactly(count):
        data = bytearray()
        while len(data) < count:
            piece = connection.recv(min(count - len(data), 65536))
            if not piece:
                raise EOFError
            data += piece
        return bytes(data)

    size = struct.unpack(">I", exactly(4))[0]
    if not 0 < size <= MAX_FRAME:
        raise Refused("protocol", "That request is too large.")
    return exactly(size)


def frame(value):
    data = json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode("utf-8", "replace")
    if len(data) > MAX_FRAME:
        data = json.dumps({**value, "ok": False, "result": None, "error": {
            "code": "large", "message": "The answer is too large to send."}}).encode()
    return struct.pack(">I", len(data)) + data


def handle(workspace, connection):
    connection.settimeout(10)
    try:
        request = json.loads(receive(connection).decode("utf-8"))
    except (EOFError, socket.timeout, ConnectionError):
        return
    except (Refused, ValueError, RecursionError):
        request = None
    reply = workspace.answer(request, client=connection)
    try:
        connection.sendall(frame(reply))
    except OSError:
        pass


class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True
    request_queue_size = 8


def serve():
    root, environment = os.environ["MUSTER_ROOT"], os.environ["MUSTER_ENVIRONMENT"]
    facts = isolation(root, int(os.environ.get("MUSTER_DISK_LIMIT", "0")))
    isolated = is_isolated(facts)
    workspace = Workspace(root, environment, facts, isolated, sole=isolated)

    class Handler(socketserver.BaseRequestHandler):
        def handle(self):
            handle(workspace, self.request)

    try:
        os.unlink(SOCKET)
    except FileNotFoundError:
        pass
    os.umask(0o007)
    with Server(SOCKET, Handler) as server:
        os.umask(0o022)
        server.serve_forever()


def relay(path=SOCKET):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as far:
        far.connect(path)
        while True:
            ready, _, _ = select.select([0, far], [], [])
            if far in ready:
                data = far.recv(65536)
                if not data:
                    return
                view = memoryview(data)
                while view:
                    view = view[os.write(1, view):]
            if 0 in ready:
                data = os.read(0, 65536)
                if not data:
                    return
                far.sendall(data)


if __name__ == "__main__":
    if sys.argv[1:] == ["serve"]:
        serve()
    elif sys.argv[1:] == ["relay"]:
        relay()
    elif sys.argv[1:] == ["scan"]:
        try:
            print(json.dumps(scan(json.load(sys.stdin))))
        except Refused as refused:
            print(json.dumps({"refused": [refused.code, str(refused)]}))
        except OSError as error:
            print(json.dumps({"refused": ["system", os.strerror(error.errno or 0)]}))
    else:
        sys.exit("usage: workspace.py serve|relay|scan")
