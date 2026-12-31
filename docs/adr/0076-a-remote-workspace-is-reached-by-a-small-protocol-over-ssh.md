# A remote workspace is reached by a small protocol over SSH

ADR 0075 settled where a step acts. This is how Muster gets there, and what holds a teammate in once
it does. How a teammate works through it is ADR 0077.

**macOS's own OpenSSH.** Muster runs `/usr/bin/ssh`. It is maintained, macOS updates it, and it is
what the person's server already speaks. A Swift SSH library would make Muster answer for the
cryptography and its fixes. The programs are run with their arguments and no shell, `-F /dev/null` leaves
out every file of the person's and the system's, and `OpenSSHTransport.options` turns off proxies, local
commands, tunnels, forwarding, shared connections, prompts and learning new host keys. A test asks
`ssh -G` what it would really do. Host, port and user are checked when they are typed and again when
they are read back, so none can pass for an option.

**A protocol, not a shell.** One connection carries one request and one answer: a length and some
JSON. `remote/workspace.py` lists, finds, searches, reads, reads git, writes, removes and runs a command, and
knows nothing else. A
request has no field for the host, the user or an option, and nothing the model writes reaches the two
that say where. Those carry the workspace's id and root as the person set them up, and the worker
compares them with its own before it does anything: its own are the ones it uses. A worker set up again over
another folder refuses what was meant for the first, instead of doing it and being told apart by its answer.
The protocol's number went up to 2 for this, so a worker from before, which would not compare, refuses too.

An answer counts only if it is for this request, from this workspace and this root, and whole: each operation
has its own list of what it must say, a file's content has to match its hash, and a command has to say
how it ended. Anything less is an error and is not tried again, because something may have run. A command's
time limit is checked here before a connection opens, and there again. Text from the other side is
cut to a line before it is shown, and `ssh`'s own messages are matched, never shown.

A connection for each request costs a few tenths of a second and makes the rest simple: a key taken off
the server stops working at the next request, and hanging up is how Muster says stop.

**The host's key comes first.** Muster reads the server's Ed25519 key, shows its fingerprint, and
trusts it only when the person says it is the one on the machine. With another key, `ssh` ends before
signing in. Changing the server forgets the key.

**A key for each workspace.** Muster makes it, and the private half goes to the Keychain. To sign in, it
goes through a pipe to an `ssh-agent` started for that request, so it is never in an argument, a file or
the state. Rotating makes another. Revoking deletes it here; taking the line off the server is what
closes the door. If the Keychain will not delete it, Muster stops using it at once and says so, and the
workspace stays in the list, shut, until a retry has read back that the key is gone: with the entry
goes the only name the key could be found by. The server, its key, the workspace's key and the root all raise the revision, so
whoever worked there stops (ADR 0075).

**Two containers, neither with root.** A folder does not hold a shell in. Each workspace has:

- a *gateway* with the SSH server and no files. It has one user, one key and a forced command that
  copies bytes to a Unix socket;
- a *worker* with the files, the command shell and **no network at all**. It never sees a key.

Both run without capabilities, with a read-only system, filtered system calls and limits on memory,
processor and processes. The worker's disk is a file system of its own, because Docker does not limit a volume.
The owner sets this up as the administrator of the machine; the workspace's key opens nothing else on
it, and no Docker socket goes inside.

**Not knowing is not being isolated.** The worker reads what the kernel says about itself. If anything is
missing or cannot be read, it does nothing but say so, and Muster refuses it too. This catches a workspace
set up wrong. It does not catch a server that lies: the server is the person's own.

**Paths are walked, not compared.** Checking a path and then opening it leaves a gap in which a link
can be swapped in. `locate` opens each folder from the one before, never through a link, and reads links to
walk them by the same rules. Writing puts a new file in place of the old one.

## What this does not do

- Say by itself whether a step ran when the connection drops. `dropped` and `timedOut` say it may have, and
  ADR 0077 says how it is found out.
- Keep a command from changing `workspace.py`'s own process, which has the same user. It could lie about
  its own workspace, and gain nothing outside it.
- Let a workspace reach a network, not even for packages. The image has to bring what is needed.
- Notice another disk mounted on the same folder of the same workspace. The id and the root are what the
  person sets up, and those did not change.
- Clean up if Muster itself is killed in the middle of a request: an `ssh-agent` with an expired key
  stays until the Mac restarts.
