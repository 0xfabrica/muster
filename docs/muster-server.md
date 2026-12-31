# Muster Server: setting one up and keeping it

Muster without a window, on a Linux machine of yours (ADR 0078). You give a teammate work and disconnect. It goes on until
it ends or needs a yes, through restarts of the server.

For now you speak to it from that machine. Pairing a Mac or an iPhone comes next.

## Setting it up

It needs Docker and about 1 GB of memory, on a machine that runs nothing you depend on (see
[where not to put a workspace](remote-workspaces.md#where-not-to-put-it)).

1. Build the two images from the repository, and make the workspace's disk as in
   [remote-workspaces.md](remote-workspaces.md#what-it-needs), owned by `10002:10000`.
2. In `server/`, copy `server.example.json` to `server.json`. Give each workspace and teammate an id of its own (`uuidgen`).
3. Put the provider's key in `server/provider-key` and close it: `sudo chown 10010:10010 provider-key && sudo chmod 400 provider-key`.
   A key that others can read is refused.
4. Write `.env` with the values `compose.yaml` names, and start it:

```bash
docker compose -f server/compose.yaml up -d
```

`server.json`, `provider-key` and `.env` are yours: git ignores them.

## Using it

Everything is a command in the server's container:

```bash
docker exec muster-server-1 muster-server send Ada "Find out why the build fails"
```

| Command | What it does |
|---|---|
| `teammates` | Who is there, how their work stands, and which card waits. `recovering`: a step is being looked into, or the workspace is away |
| `messages Ada` | The conversation |
| `card ID` | Everything a yes would be for: the place, the exact command or change, and until when |
| `approve ID`, `deny ID` | Once. `taken: false` says that it had been answered |
| `stop Ada` | Ends its work and its jobs. A restart does not pick it up. A job is `stopping` until its workspace confirms it |
| `unblock Ada` | You looked, and it may go on by itself again. Writing to it does the same and gives it work |
| `jobs`, `events --after N` | What goes on by itself, and what changed since |
| `routine-add Ada "Sweep" "Look for failing tests" --daily 08:00 --days mon,fri` | One that changes something rehearses first (ADR 0056); `--act` lets it act |
| `health`, `health --ready` | Exits 0 when the server is well, and when it can also work |

`"reads": "free"` for a teammate lets it look around its workspace without a card. Everything else asks.

Changes to `server.json` and to the key count from the next start.

## What a teammate can do there

As in any [remote workspace](destinations.md), with two differences.

| Tool | On Muster Server | Covered by |
|---|---|---|
| `list_files` `find_files` `read_file` `search_files` `read_git` | Asks, unless the owner set `"reads": "free"` for that teammate | `onlyReadsGoWithoutACardAndOnlyWhenItsOwnerSaidSo` |
| `run_command` with `background` | Asks, then goes on in the workspace | `aJobAsksGoesOnAndItsEndIsTold`, `theServerFindsItAgainAndDoesNotStartAnother` |
| `job_output` `job_kill` `job_list` | Runs, for its own jobs in its workspace | `itsTeammateOrItsOwnerCanEndIt` |
| Anything on the server itself | Refused, whatever the state says | `itRunsNothingOnItself` |
| Every other tool | Refused | `onlyTheWorkspacesToolsAreThere` |

The tests are in `Tests/MusterServerTests`.

## When it stops

| What happened | What you find |
|---|---|
| The server ended, on purpose or not | It starts, asks its workspace what became of what it was doing, and goes on |
| A card was waiting | It still waits, the same one |
| The workspace ended too, in the middle of a step | `blocked`: nobody knows whether it ran. Its routines wait too. Look, then write to the teammate or say `unblock` |
| The workspace is away for a while | Its jobs go on there. What was asked, Stop included, is settled when it is back |
| Only the workspace started again | Its jobs are `lost`, and nothing is started again |
| The disk is full | It does nothing it cannot write down, `health` fails, and what you send is refused: send it again |
| The provider does not answer | The work is `failed` with the reason. Write again |

## Copies, and going back

```bash
docker exec muster-server-1 muster-server backup /var/lib/muster/copy.json
```

A copy has every conversation and no key: keep it as you would keep those. It keeps a week of daily ones in `Backups/`
too. To put one back, stop the server and run `restore` on the same data:

```bash
docker compose -f server/compose.yaml run --rm server restore /var/lib/muster/copy.json
```

What was there is kept beside it. The server then starts **held**: nothing goes on, its old cards cannot be answered and its
routines are off. Look at it, say `resume`, and turn on each routine you want. If the server it was copied from still runs, stop it first:
they would share a workspace.

**A new version.** Make a copy, build the new image and start it. **Going back:** start the old image. If the new one had changed
the data, the old one says so and changes nothing. Then restore the copy you made.

## Testing it

| What | How | What it shows |
|---|---|---|
| On any system | `./scripts/test-shards.sh`, `./scripts/test-linux.sh` | `MusterServerTests`, with the audits' `Review27Tests`, `Review27bTests` and `Review27cTests`: restarts at each point, answers that compete, copies, routines, jobs and secrets, with a workspace in memory. On Linux, also the engine's own tests that do not need a Mac |
| In containers | `scripts/server-lab.py build` and `test`, on a Linux to throw away | The real images: killed in the middle, ten answers at once, a full disk, and a workspace that looks for the key |

On a Mac the lab needs a colima profile made for it. It uses no real key and has no way out to a network:

```bash
scripts/server-lab.py test --vm muster-build
```
