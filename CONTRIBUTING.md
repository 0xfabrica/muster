# Contributing to Muster

Thanks for helping. Issues and pull requests are welcome, from a typo to a new tool: open one
whenever you like. Muster is a native macOS app in Swift, with no dependencies beyond Apple's
frameworks. This page covers how to get set up and what a change needs before it is merged.

## Before you start

- **Bugs and ideas** go in [GitHub Issues](../../issues). Search first; one problem per issue.
- **Security problems** never go in a public issue: see [SECURITY.md](SECURITY.md).
- **Larger changes** (a new tool, a new brain, anything that changes how teammates act on your
  Mac) start as an issue, so the design is agreed before the code is written.

## Set up

You need an Apple silicon Mac on macOS 14 or later and Swift 6.2 or later. The Command Line Tools
are enough (`xcode-select --install`).

```sh
git clone https://github.com/0xfabrica/muster.git
cd muster
./scripts/dev.sh        # builds the app and reopens it on every save
./scripts/test.sh       # runs the tests
```

[docs/development.md](docs/development.md) explains the local signing identity that stops the
Keychain asking for your password after every build.

## How the code is laid out

Read [AGENTS.md](AGENTS.md) first. It is short, and it is the same guide coding agents follow:
where code lives, the commands, and the product rules. Then, as needed:

- [docs/architecture.md](docs/architecture.md): what each file holds and how one answer runs.
- [GLOSSARY.md](GLOSSARY.md): the words Muster uses (teammate, brain, handoff, room).
- [docs/adr](docs/adr): the decisions that would surprise a reader.

## What a change needs

- It builds without warnings: `swift build -Xswiftc -warnings-as-errors`.
- The tests pass, with no way off the Mac: `./scripts/test-offline.sh`. New behavior comes with a
  test in `Tests/MusterCoreTests`, built on `AppModel.offline`.
- A change you can see is checked in light and dark with `swift run MusterSnapshot`, and its pull
  request shows the same state before and after, at the same size and theme.
- Anything a teammate can do that leaves the Mac (send, post, pay, delete) asks first, in the chat.
- Interface words follow [GLOSSARY.md](GLOSSARY.md); values come from `Theme`.

## The clean-room rule

Ideas from other products are welcome; their code, names, copy, art and private APIs are not.
Describe the idea in your own words and design it fresh (see
[ADR 0001](docs/adr/0001-clean-room.md)). Models are reached only through public, documented APIs
with the person's own key, or locally.

## Pull requests

- Work on a branch and open the pull request against `main`. One change per pull request.
- Say what changed, why, and how you checked it. The template asks for each.
- CI builds and runs the offline tests on macOS; it must be green before a merge.

By contributing, you agree that your work is released under the project's [MIT License](LICENSE).
Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md).
