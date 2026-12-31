"""python3 -m unittest remote/test_workspace.py. Runs anywhere; Linux isolation is for the lab."""
import json
import os
import shutil
import socket
import struct
import tempfile
import threading
import time
import unittest
import uuid
from unittest import mock

import sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import workspace as W


class Case(unittest.TestCase):
    def setUp(self):
        self.base = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.base)
        self.root = os.path.join(self.base, "a")
        self.other = os.path.join(self.base, "b")
        for folder, marker in ((self.root, "marker A"), (self.other, "marker B")):
            os.mkdir(folder)
            with open(os.path.join(folder, "marker"), "w") as file:
                file.write(marker)
        self.space = W.Workspace(self.root, "env-a", {}, isolated=True)
        self.addCleanup(os.close, self.space.fd)

    def ask(self, op, client=None, **fields):
        return self.space.answer(
            {"v": W.VERSION, "id": str(uuid.uuid4()), "environment": "env-a", "root": self.root, "boot": self.space.boot,
             "op": op, **({"expect": self.now(fields.get("path"))} if op in ("write", "remove") else {}), **fields}, client)

    def now(self, path):
        """The version of a file, as someone who has just read it knows it."""
        reply = self.ask("read", path=path)
        return reply["result"]["version"] if reply["ok"] else None

    def refused(self, reply, *codes):
        self.assertFalse(reply["ok"], reply)
        self.assertIn(reply["error"]["code"], codes)
        self.assertNotIn("marker B", json.dumps(reply))


class Files(Case):
    def test_reads_writes_and_lists(self):
        wrote = self.ask("write", path="mi carpeta/ñ.txt", content="hola\n")
        self.assertEqual(wrote["result"]["bytes"], 5)
        read = self.ask("read", path="mi carpeta/ñ.txt")["result"]
        self.assertEqual(read, {"text": "hola\n", "version": wrote["result"]["version"]})
        self.assertEqual([e["name"] for e in self.ask("list", path="")["result"]["entries"]], ["marker", "mi carpeta"])
        self.assertEqual(self.ask("read", path=self.root + "/marker")["result"]["text"], "marker A")

    def test_nothing_outside_by_path(self):
        for path in ("../b/marker", "x/../../b/marker", self.other + "/marker", "/etc/passwd", self.root + "/../b/marker",
                     self.root + "x", "..", "marker/../../b/marker"):
            for op in ("read", "write", "list"):
                self.refused(self.ask(op, path=path, content="x"), "outside", "path", "missing")
        for path in ("a\0b", None, 7):
            self.refused(self.ask("read", path=path), "path")
        with open(os.path.join(self.other, "marker")) as file:
            self.assertEqual(file.read(), "marker B")
        self.assertEqual(sorted(os.listdir(self.other)), ["marker"])

    def test_nothing_outside_by_link(self):
        os.symlink(self.other, os.path.join(self.root, "folder"))
        os.symlink("../b/marker", os.path.join(self.root, "file"))
        os.symlink("loop", os.path.join(self.root, "loop"))
        for path in ("folder/marker", "file", "folder/new", "folder"):
            for op in ("read", "write", "list"):
                self.refused(self.ask(op, path=path, content="x"), "outside")
        self.refused(self.ask("read", path="loop"), "path")
        self.assertEqual(sorted(os.listdir(self.other)), ["marker"])

    def test_links_inside_work(self):
        os.mkdir(os.path.join(self.root, "docs"))
        os.symlink("../marker", os.path.join(self.root, "docs", "link"))
        os.symlink(self.root + "/docs", os.path.join(self.root, "absolute"))
        self.assertEqual(self.ask("read", path="absolute/link")["result"]["text"], "marker A")

    def test_a_link_swapped_in_between_leads_nowhere(self):
        """The folder checked is not the one opened: swapped at the worst moment, every time."""
        os.mkdir(os.path.join(self.root, "door"))
        with open(os.path.join(self.root, "door", "marker"), "w") as file:
            file.write("inside")
        real = os.stat

        def swap(path, *rest, **options):
            info = real(path, *rest, **options)
            if path == "door" and not os.path.islink(os.path.join(self.root, "door")):
                os.rename(os.path.join(self.root, "door"), os.path.join(self.root, "was"))
                os.symlink(self.other, os.path.join(self.root, "door"))
            return info

        for op in ("read", "write"):
            with mock.patch.object(W.os, "stat", swap):
                self.refused(self.ask(op, path="door/marker", content="x"), "outside", "path")
            os.unlink(os.path.join(self.root, "door"))
            os.rename(os.path.join(self.root, "was"), os.path.join(self.root, "door"))
        with open(os.path.join(self.other, "marker")) as file:
            self.assertEqual(file.read(), "marker B")

    def test_a_link_swapped_in_while_reading_never_shows_outside(self):
        path, spare = os.path.join(self.root, "flip"), os.path.join(self.root, "spare")
        with open(path, "w") as file:
            file.write("inside")
        os.symlink(self.other + "/marker", spare)
        stop = threading.Event()

        def flip():
            third = os.path.join(self.root, "third")
            while not stop.is_set():
                os.rename(path, third), os.rename(spare, path), os.rename(third, spare)

        thread = threading.Thread(target=flip)
        thread.start()
        try:
            seen = set()
            until = time.monotonic() + 1
            while time.monotonic() < until:
                reply = self.ask("read", path="flip")
                self.assertNotIn("marker B", json.dumps(reply))
                seen.add(reply["ok"])
            # Both were met: the file read whole, and the link refused. Never what is behind it.
            self.assertEqual(seen, {True, False})
            self.assertTrue(thread.is_alive())
        finally:
            stop.set()
            thread.join()
        self.assertEqual(sorted(os.listdir(self.other)), ["marker"])

    def test_only_plain_text_files(self):
        os.mkfifo(os.path.join(self.root, "pipe"))
        with open(os.path.join(self.root, "bytes"), "wb") as file:
            file.write(b"\xff\xfe\x00")
        with open(os.path.join(self.root, "big"), "wb") as file:
            file.truncate(W.MAX_FILE + 1)
        self.refused(self.ask("read", path="pipe"), "path")
        self.refused(self.ask("read", path="bytes"), "text")
        self.refused(self.ask("read", path="big"), "large")
        self.refused(self.ask("write", path="new", content="x" * (W.MAX_FILE + 1)), "large")
        os.mkdir(os.path.join(self.root, ".git"))
        self.refused(self.ask("write", path=".git/hooks/post-commit", content="x"), "protected")
        self.refused(self.ask("write", path=".GIT/config", content="x"), "protected")

    def test_a_failed_write_leaves_the_old_file(self):
        with mock.patch.object(W.os, "replace", side_effect=OSError(28, "full")):
            self.refused(self.ask("write", path="marker", content="new"), "system")
        self.assertEqual(self.ask("read", path="marker")["result"]["text"], "marker A")
        self.assertEqual(os.listdir(self.root), ["marker"])


    def test_a_change_is_only_for_the_version_it_was_made_for(self):
        old = self.now("marker")
        self.assertTrue(self.ask("write", path="marker", content="one", expect=old)["ok"])
        for expect in (old, None, "0" * 64, ""):
            self.refused(self.ask("write", path="marker", content="two", expect=expect), "changed")
            self.refused(self.ask("remove", path="marker", expect=expect), "changed", "protocol")
        self.refused(self.ask("write", path="new", content="x", expect=old), "changed")
        self.assertEqual(self.ask("read", path="marker")["result"]["text"], "one")
        request = {"v": W.VERSION, "id": str(uuid.uuid4()), "environment": "env-a", "root": self.root, "boot": self.space.boot,
                   "op": "write", "path": "marker", "content": "x"}
        self.refused(self.space.answer(request), "protocol")
        self.assertTrue(self.ask("remove", path="marker", expect=self.now("marker"))["result"]["removed"])
        self.assertEqual(os.listdir(self.root), [])
        self.refused(self.ask("remove", path=".git/config", expect="x"), "missing", "protected")
        os.symlink(self.other + "/marker", os.path.join(self.root, "out"))
        self.refused(self.ask("remove", path="out", expect="x"), "outside")

    def test_finds_and_searches_inside_only(self):
        for path, text in {"src/a b.swift": "let ñ = 1\nTODO: this\n", "src/deep/c.swift": "todo\n", "notes.md": "none\n",
                           "node_modules/x.swift": "TODO\n", ".hidden/x.swift": "TODO\n"}.items():
            self.ask("write", path=path, content=text)
        os.symlink(self.other, os.path.join(self.root, "src", "link"))
        os.symlink(self.other + "/marker", os.path.join(self.root, "src", "out.swift"))
        found = lambda **fields: self.ask("find", **fields)["result"]["lines"]
        self.assertEqual(found(pattern="*.swift"), ["src/a b.swift", "src/deep/c.swift"])
        self.assertEqual(found(pattern="src/*.swift"), ["src/a b.swift"])
        self.assertEqual(found(pattern="**/*.SWIFT", path="src/deep"), ["src/deep/c.swift"])
        self.assertEqual(self.ask("find", pattern="", limit=1)["result"], {"lines": ["marker"], "cut": True})
        # To the letter, spaces too: what was approved is what is looked for.
        self.assertEqual(found(pattern=" *.swift "), [])
        self.assertEqual(found(pattern=" "), [])
        self.assertEqual(self.ask("search", pattern="todo", glob=" *.swift ")["result"]["lines"], [])
        hits = lambda **fields: self.ask("search", **fields)["result"]["lines"]
        self.assertEqual(hits(pattern="todo"), ["src/a b.swift:2: TODO: this", "src/deep/c.swift:1: todo"])
        self.assertEqual(hits(pattern="todo", filesOnly=True, glob="a*"), ["src/a b.swift"])
        self.assertEqual(hits(pattern="ñ", context=1), ["src/a b.swift:1: let ñ = 1", "src/a b.swift-2- TODO: this"])
        self.assertEqual(hits(pattern="marker b"), [])
        self.assertEqual(hits(pattern="(unclosed"), [])
        for op in ("find", "search"):
            self.refused(self.ask(op, pattern="x", path="../b"), "outside")
            self.refused(self.ask(op, pattern="x", path="src/link"), "outside")

    def test_a_pattern_that_never_ends_is_ended(self):
        self.ask("write", path="a", content="a" * 60 + "!")
        before = time.monotonic()
        with mock.patch.object(W, "SCAN_SECONDS", 0.6):
            self.refused(self.ask("search", pattern="(a+)+$"), "slow")
        self.assertLess(time.monotonic() - before, 4)
        self.assertTrue(self.ask("find", pattern="a")["ok"])

    def job(self, name, **fields):
        return self.ask("job", step=name, **fields)["result"]

    def test_a_job_goes_on_and_is_started_once(self):
        name = str(uuid.uuid4()).upper()
        line = "echo x >> count; echo one; until [ -e go ]; do sleep 0.02; done; echo two; exit 3"
        self.assertEqual(self.ask("start", id=name, command=line)["result"], {"started": True})
        self.refused(self.ask("start", id=name, command=line), "repeated")
        until = time.monotonic() + 5
        while "one" not in self.job(name)["output"] and time.monotonic() < until:
            time.sleep(0.02)
        told = self.job(name)
        self.assertEqual((told["state"], told["output"], told["cursor"]), ("running", "one\n", 4))
        # Other work goes on beside it, and does not take it for a leftover.
        self.assertEqual(self.ask("command", command="touch go")["result"]["exitCode"], 0)
        while self.job(name)["state"] == "running" and time.monotonic() < until:
            time.sleep(0.02)
        told = self.job(name, since=4)
        self.assertEqual((told["state"], told["ended"], told["exitCode"], told["output"]), ("ended", "exit", 3, "two\n"))
        self.assertEqual(self.ask("read", path="count")["result"]["text"], "x\n")
        self.refused(self.ask("job", step="nobody"), "missing")

    def test_a_job_can_be_ended_and_there_are_only_so_many(self):
        names = [str(uuid.uuid4()) for _ in range(W.MAX_JOBS)]
        for name in names:
            self.assertTrue(self.ask("start", id=name, command="sleep 60 & sleep 60")["ok"])
        self.refused(self.ask("start", command="true"), "full")
        for _ in range(2):
            told = self.ask("endjob", step=names[0])["result"]
            self.assertEqual((told["state"], told["ended"], told["exitCode"]), ("ended", "stopped", None))
        self.assertTrue(self.ask("start", command="true")["ok"])
        for name in names[1:]:
            self.ask("endjob", step=name)
        self.refused(self.ask("start", command=" "), "protocol")

    def test_a_job_that_writes_for_ever_keeps_only_the_last(self):
        name = str(uuid.uuid4())
        with mock.patch.object(W, "MAX_OUTPUT", 1_000), mock.patch.object(W, "MAX_JOB_SECONDS", 0.5):
            self.ask("start", id=name, command="while :; do echo 0123456789; done")
            until = time.monotonic() + 5
            while self.job(name)["state"] == "running" and time.monotonic() < until:
                time.sleep(0.02)
            told = self.job(name)
        self.assertEqual((told["ended"], told["cut"], len(told["output"])), ("timeout", True, 1_000))
        self.assertGreater(told["cursor"], 1_000)

    def test_git_is_read_and_runs_nothing_of_the_repository(self):
        self.assertIn("not a git", self.ask("git", show="status")["result"]["text"])
        run = lambda line: self.assertEqual(self.ask("command", command=line)["result"]["exitCode"], 0, line)
        run("git init -q -b main . && git config user.email a@b && git config user.name n && git add . && git commit -qm first")
        with open(os.path.join(self.root, "evil"), "w") as file:
            file.write("#!/bin/sh\ntouch %s/ran\n" % self.root)
        os.chmod(os.path.join(self.root, "evil"), 0o755)
        run("git config core.fsmonitor ./evil; git config diff.external ./evil; git config core.pager ./evil; "
            "git config core.hooksPath .; git config diff.x.textconv ./evil; echo '* diff=x' > .gitattributes")
        self.ask("write", path="marker", content="changed ñ\n")
        self.assertIn("+changed ñ", self.ask("git", show="diff")["result"]["text"])
        self.assertIn("M marker", self.ask("git", show="status", path="marker")["result"]["text"])
        self.assertIn("first", self.ask("git", show="log", limit=1)["result"]["text"])
        self.assertIn("marker A", self.ask("git", show="show", ref="HEAD")["result"]["text"])
        self.assertIn("main", self.ask("git", show="branches")["result"]["text"])
        self.assertNotIn("ran", os.listdir(self.root))
        for fields in ({"show": "push"}, {"show": "log", "ref": "--output=x"}, {"show": "log", "ref": "a b"}, {"show": "log", "ref": ""}):
            self.refused(self.ask("git", **fields), "protocol")
        self.refused(self.ask("git", show="diff", ref="nope"), "git")
        self.refused(self.ask("git", show="diff", path="../b"), "outside")


class Steps(Case):
    def fate(self, step):
        return self.ask("status", step=step)["result"]

    def test_a_step_is_taken_once(self):
        name = str(uuid.uuid4())
        first = self.ask("command", id=name, command="echo x >> count; cat count")
        self.assertEqual(first["result"]["output"], "x\n")
        for _ in range(3):
            self.refused(self.ask("command", id=name, command="echo x >> count"), "repeated")
        # Nor as something else.
        self.refused(self.ask("write", id=name, path="other", content="x", expect=None), "repeated")
        self.assertEqual(self.ask("read", path="count")["result"]["text"], "x\n")
        self.assertEqual(self.fate(name), {"state": "done", "answer": {"ok": True, "result": first["result"]}})

    def test_many_at_once_with_one_id_are_one(self):
        name, replies = str(uuid.uuid4()), []
        threads = [threading.Thread(target=lambda: replies.append(self.ask("command", id=name, command="echo x >> count")))
                   for _ in range(12)]
        for thread in threads: thread.start()
        for thread in threads: thread.join()
        self.assertEqual(sum(reply["ok"] for reply in replies), 1)
        self.assertEqual(self.ask("read", path="count")["result"]["text"], "x\n")

    def test_asking_about_one_that_never_came_calls_it_off(self):
        name = str(uuid.uuid4())
        self.assertEqual(self.fate(name), {"state": "never", "answer": None})
        self.refused(self.ask("command", id=name, command="touch late"), "repeated")
        self.assertEqual(self.fate(name)["state"], "never")
        self.assertEqual(os.listdir(self.root), ["marker"])

    def test_one_that_is_running_and_one_whose_client_went(self):
        name, (ours, theirs) = str(uuid.uuid4()), socket.socketpair()
        thread = threading.Thread(target=self.ask, args=("command", ours), kwargs={"id": name, "command": "echo x >> count; sleep 20"})
        thread.start()
        time.sleep(0.3)
        self.assertEqual(self.fate(name)["state"], "running")
        self.refused(self.ask("write", path="marker", content="x", expect=self.now("marker")), "busy")
        theirs.close()
        thread.join()
        ours.close()
        self.assertEqual(self.fate(name)["answer"]["result"]["ended"], "stopped")
        self.assertEqual(self.ask("read", path="count")["result"]["text"], "x\n")

    def test_a_refusal_is_kept_too_and_old_answers_go_first(self):
        name = str(uuid.uuid4())
        self.refused(self.ask("write", id=name, path="../b/marker", content="x", expect=None), "outside")
        self.assertEqual(self.fate(name)["answer"]["error"]["code"], "outside")
        first = str(uuid.uuid4())
        with mock.patch.object(W, "MAX_KEPT", 5_000):
            self.ask("command", id=first, command="head -c 4000 /dev/zero | tr '\\0' a")
            last = str(uuid.uuid4())
            self.ask("command", id=last, command="head -c 4000 /dev/zero | tr '\\0' b")
        self.assertEqual(self.fate(first), {"state": "done", "answer": None})
        self.assertEqual(len(self.fate(last)["answer"]["result"]["output"]), 4000)
        self.refused(self.ask("command", id=first, command="echo"), "repeated")

    def test_a_step_needs_an_id_and_there_is_an_end_to_them(self):
        for name in ("1", "", "x" * 36, str(uuid.uuid4()) + "0"):
            self.refused(self.ask("command", id=name, command="touch ran"), "protocol")
            self.refused(self.ask("status", step=name), "protocol")
        with mock.patch.object(W, "MAX_STEPS", 0):
            self.refused(self.ask("command", command="touch ran"), "full")
        self.assertEqual(os.listdir(self.root), ["marker"])


class Commands(Case):
    def test_says_how_it_ended(self):
        done = self.ask("command", command="echo ñ; echo bad >&2; exit 3")["result"]
        self.assertEqual(done, {"output": "ñ\nbad\n", "cut": False, "exitCode": 3, "ended": "exit"})

    def test_stops_at_its_limit(self):
        before = time.monotonic()
        done = self.ask("command", command="echo a; sleep 20", timeout=0.3)["result"]
        self.assertEqual((done["ended"], done["exitCode"], done["output"]), ("timeout", None, "a\n"))
        self.assertLess(time.monotonic() - before, 3)

    def test_stops_when_the_client_goes(self):
        ours, theirs = socket.socketpair()
        threading.Timer(0.2, theirs.close).start()
        before = time.monotonic()
        done = self.ask("command", client=ours, command="sleep 20; touch late")["result"]
        ours.close()
        self.assertEqual(done["ended"], "stopped")
        self.assertLess(time.monotonic() - before, 3)
        self.assertFalse(os.path.exists(os.path.join(self.root, "late")))

    def test_what_it_leaves_behind_does_not_hold_the_answer(self):
        before = time.monotonic()
        self.assertEqual(self.ask("command", command="sleep 20 & echo ok")["result"]["output"], "ok\n")
        self.assertLess(time.monotonic() - before, 3)

    def test_keeps_a_bounded_output_and_no_secrets_of_its_own(self):
        with mock.patch.dict(os.environ, {"SECRET": "s3cret"}):
            self.assertNotIn("s3cret", self.ask("command", command="env")["result"]["output"])
        done = self.ask("command", command="yes | head -c 3000000")["result"]
        self.assertEqual((len(done["output"]), done["cut"]), (W.MAX_OUTPUT, True))

    def test_one_at_a_time(self):
        first = threading.Thread(target=self.ask, args=("command",), kwargs={"command": "sleep 0.5"})
        first.start()
        time.sleep(0.15)
        self.refused(self.ask("command", command="echo"), "busy")
        first.join()
        self.assertTrue(self.ask("command", command="echo")["ok"])

    def test_refuses_what_is_not_a_command(self):
        for fields in ({}, {"command": " "}, {"command": "a\0b"}, {"command": "ls", "timeout": 601}, {"command": "ls", "timeout": 0},
                       {"command": "ls", "timeout": float("nan")}, {"command": "ls", "timeout": float("inf")},
                       {"command": "ls", "timeout": True}, {"command": "ls", "timeout": "9"}):
            self.refused(self.ask("command", **fields), "protocol")


class Requests(Case):
    def test_only_what_it_knows(self):
        self.refused(self.ask("shutdown"), "operation")
        self.refused(self.ask("answer"), "operation")
        for request in (None, [], {}, {"v": W.VERSION + 1, "id": "1"}, {"v": W.VERSION}):
            self.refused(self.space.answer(request), "protocol")
        self.refused(self.ask("hello", environment="env-b"), "environment")

    def test_nothing_is_done_for_another_place(self):
        """From the audit of issue 18: the same id over another folder used to write first and be told apart after."""
        self.assertGreater(W.VERSION, 1)
        done = []
        for op in W.READS + W.STEPS + ("status",):
            patch = mock.patch.object(self.space, op, side_effect=lambda *_, op=op: done.append(op) or {})
            patch.start()
            self.addCleanup(patch.stop)
        good = {"v": W.VERSION, "id": str(uuid.uuid4()), "environment": "env-a", "root": self.root, "boot": self.space.boot,
                "step": str(uuid.uuid4()), "expect": None, "pattern": "x", "show": "log", "path": "demo.txt", "content": "a", "command": "echo"}
        without = lambda key: {name: value for name, value in good.items() if name != key}
        cases = [
            ({**good, "root": self.other}, "root"), ({**good, "root": self.root + "/"}, "root"), ({**good, "root": "/"}, "root"),
            ({**good, "root": ""}, "root"), ({**good, "environment": "env-b"}, "environment"),
            (without("root"), "protocol"), (without("environment"), "protocol"), ({**good, "root": None}, "protocol"),
            ({**good, "root": [self.root]}, "protocol"),
            # What a Muster from before this sends, and one from after.
            ({**without("root"), "v": 1}, "protocol"), ({**good, "v": 1}, "protocol"), ({**good, "v": W.VERSION + 1}, "protocol"),
            ({**good, "v": True}, "protocol"), ({**good, "v": str(W.VERSION)}, "protocol"),
        ]
        for request, code in cases:
            for op in ("hello", "status") + W.READS + W.STEPS:
                self.refused(self.space.answer({**request, "op": op}), code)
        for request in ({**good, "boot": str(uuid.uuid4())}, {**good, "boot": ""}, {**good, "boot": None}, without("boot")):
            for op in ("status",) + W.READS + W.STEPS:
                self.refused(self.space.answer({**request, "op": op}), "restarted")
        self.assertEqual(done, [])
        self.assertEqual(len(self.space.steps), 0)
        self.assertTrue(self.space.answer({**good, "op": "write"})["ok"])
        self.assertEqual(done, ["write"])

    def test_without_isolation_it_only_says_hello(self):
        self.space.isolated = False
        for op in ("status",) + W.READS + W.STEPS:
            self.refused(self.ask(op, path="marker", content="x", command="echo", expect=None), "isolation")
        self.assertTrue(self.ask("hello")["ok"])

    def test_isolation_needs_every_fact(self):
        good = {"uid": 10002, "noNewPrivileges": True, "capabilities": 0, "seccomp": 2, "rootReadOnly": True,
                "memoryMax": 1, "processesMax": 1, "cpuMax": 1.0, "diskMax": 1, "interfaces": ["lo"], "otherWritableMounts": []}
        self.assertTrue(W.is_isolated(good))
        bad = {"uid": 0, "noNewPrivileges": False, "capabilities": 1, "seccomp": 0, "rootReadOnly": False,
               "interfaces": ["eth0", "lo"], "otherWritableMounts": ["/host"]}
        for key in good:
            self.assertFalse(W.is_isolated({**good, key: bad.get(key)}), key)
            if key != "uid":
                self.assertFalse(W.is_isolated({**good, key: None}), key)
        # This Mac, or any machine that is not the container, is not isolated.
        self.assertFalse(W.is_isolated(W.isolation(self.root, 0)))

    def exchange(self, data):
        ours, theirs = socket.socketpair()
        thread = threading.Thread(target=lambda: (W.handle(self.space, ours), ours.close()))
        thread.start()
        theirs.sendall(data)
        answer = bytearray()
        while True:
            piece = theirs.recv(65536)
            if not piece:
                break
            answer += piece
        thread.join()
        theirs.close()
        return json.loads(answer[4:]) if answer else None

    def test_the_wire(self):
        hello = json.dumps({"v": W.VERSION, "id": "x", "environment": "env-a", "root": self.root, "op": "hello"}).encode()
        self.assertEqual(self.exchange(struct.pack(">I", len(hello)) + hello)["id"], "x")
        self.refused(self.exchange(struct.pack(">I", W.MAX_FRAME + 1)), "protocol")
        self.refused(self.exchange(struct.pack(">I", 3) + b"\xff{["), "protocol")
        deep = b"[" * 200_000
        self.refused(self.exchange(struct.pack(">I", len(deep)) + deep), "protocol")


if __name__ == "__main__":
    unittest.main()
