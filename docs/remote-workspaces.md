# Remote workspaces: setting one up and testing it

A remote workspace is a folder on a Linux machine of yours, held in two containers (ADR 0076), where a teammate
can work one approved step at a time (ADR 0077).

## Using one

1. Settings ▸ Remote workspaces: add it by name and folder, and save its server.
2. Copy Muster's key into the workspace's `authorized_keys`.
3. Read the fingerprint, compare it with `ssh-keygen -l` on the machine itself, and say that it matches.
4. Connect. In the teammate's panel, under Computer, choose the workspace as the place it works in. Each has one
   teammate: to give it to another, point the first one somewhere else. A copy of a teammate has to be told where it
   works.

The teammate needs a brain that runs over an API. Every step shows a card in its chat with the place, the command
or the diff, and runs once after a yes. It has nothing on this Mac while it works there.

**Closing Muster stops everything there.** The answer runs on this Mac, so a command that is running ends when
the connection does. On opening Muster again, connect: it asks first what became of any step it was left in
doubt about, and repeats none.

## Where not to put it

Not on a machine that runs something you depend on. A workspace is meant to run commands written by
a model. The containers hold it in, but they share the machine's kernel, and a mistake there reaches
everything else on it. Use a small machine of its own.

## What it needs

Linux with cgroup v2 and Docker (rootless if you can), and about 30 MB for the image. `remote/` has all of it:

| File | What it is |
|---|---|
| `Dockerfile` | One image for both containers |
| `sshd_config` | The gateway: one user, one key, one forced command |
| `workspace.py` | The worker (`serve`) and the gateway's forced command (`relay`) |

`up()` in `scripts/remote-lab.py` is the recipe, step by step. For each workspace the administrator:

1. Makes a disk with an end: a file, a file system in it, mounted for this workspace alone.
2. Makes the gateway's host key on the machine, and reads its fingerprint there with
   `ssh-keygen -l -f host_key.pub`. It has to match the one Muster shows.
3. Puts Muster's public line in this workspace's `authorized_keys`.
4. Starts the worker with `--network none`, and the gateway with one published port, both with the
   limits in the script. `MUSTER_ENVIRONMENT` is the workspace's id in Muster, `MUSTER_ROOT` its folder.

To take a key away, empty that `authorized_keys`: it counts from the next request. Revoking in Muster deletes
its private half here and does not touch the server, so do both. To remove a
workspace, remove its two containers, its volume and its disk.

A server of yours can use the same workspace without SSH: [muster-server.md](muster-server.md).

## Testing it

| What | How | What it shows |
|---|---|---|
| Offline suite | `./scripts/test-shards.sh` | Keys, options, protocol, isolation report and setup, with a server made up in the test |
| A teammate's work | `RemoteWorkflowTests`, in the offline suite | The real `workspace.py` with a line that fails when told: approvals, lost answers, quitting, stopping, diffs and Restore |
| What it promises | `RemotePromiseTests`, `Review18Tests`, `Review26Tests`, `Review26bTests`, in the offline suite | One teammate for each, one connection at a time, answers that fall short, what a card says, and changes that look like none |
| Real SSH on this Mac | `./scripts/test-ssh.sh` | Muster against macOS's own `sshd`: host key, revoked key, lost connection, stopping, and where the private key is seen. Not isolation |
| Linux lab | `scripts/remote-lab.py up`, `test`, `down` | Two real workspaces, attacked from a shell, by paths and links, over the network and by using everything up. Beside them, one moved to another folder and one with the old protocol, which must do nothing for A |
| Muster and the lab | `MUSTER_LAB=<lab.json> ./scripts/test-ssh.sh` | Muster itself accepts what the recipe makes, a teammate reads, changes, tests and puts back a file with the line cut in the middle, one key does not open the other, and nothing is done in the moved or the old one |

The lab needs a Linux with nothing else on it, and refuses to run beside other containers. On a Mac, a
colima VM made for it, with none of your folders in it:

```bash
colima start -p muster-lab --cpu 2 --memory 2 --disk 10 --root-disk 10 --mount none --activate=false --ssh-config=false --binfmt=false
```

```bash
scripts/remote-lab.py up --vm muster-lab
```

```bash
scripts/remote-lab.py test --vm muster-lab
```

```bash
MUSTER_LAB="$(python3 -c 'import tempfile; print(tempfile.gettempdir())')/muster-lab/lab.json" MUSTER_LAB_VM=muster-lab ./scripts/test-ssh.sh
```

And to leave nothing behind:

```bash
scripts/remote-lab.py down --vm muster-lab
```

```bash
colima delete --data --force -p muster-lab
```

`test` prints what it used and no secrets. The attacks that depend on a command first run in a container with
no fences, where they have to work: one that fails there too would show nothing.

## The last run

2026-12-30, colima 0.10.3 on this Mac: Ubuntu 24.04.4 on arm64, kernel 6.8, Docker 29.5.2 (not rootless).

- `scripts/remote-lab.py test`: 87 of 87.
- Muster against the same lab: 3 of 3. Muster against macOS's `sshd`: 10 of 10.
- At rest, each workspace used about 10 MB of memory in its two containers. The image is 27 MB.

It has not been run with rootless Docker, on amd64 or on a server reached over the internet.
