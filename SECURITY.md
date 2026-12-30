# Security

Muster runs shell commands on your Mac and keeps provider keys and other secrets in your Keychain.
If you think you have found a security problem, please tell us privately.

## Report a vulnerability

Use GitHub's private vulnerability reporting: open the
[Security tab](https://github.com/0xfabrica/muster/security) of this repository and choose
**Report a vulnerability**. The report stays private between you and the maintainers until a fix is
ready. Please do not open a public issue for a vulnerability.

Include the version or commit, the macOS version, what you did, what happened, and a minimal
reproduction if you have one. Do not include API keys, tokens, passwords, private conversations or
other personal data; redact anything like that. If a secret may have been exposed, say so, rotate it
and leave the value out of the report.

## Supported versions

The latest release and `main`. Muster is early: fixes land on `main` and ship in the next release,
without backports to older ones.

## In scope

- The command sandbox and the approval model: Ask first, Auto and Full access
  ([ADR 0006](docs/adr/0006-workspace-sandbox-and-approvals.md)).
- Keychain storage of provider keys, connector credentials, Daytona API keys, mail passwords, saved
  logins, cards and addresses.
- Daytona cloud computer isolation, approval gates, and short-lived sandbox token handling
  ([ADR 0051](docs/adr/0051-cloud-computers-belong-to-one-teammate.md)).
- Connector sign-in and token handling, including OAuth and local MCP servers.
- Muster's own local HTTP servers, such as the OAuth loopback receiver.
- Muster's own outbound requests.
- Anything that lets a model, a web page, a skill, a connector, a shared teammate file or another
  person make Muster act without the person's choice.

## Full access

Full access is a deliberate, per-teammate choice made by the person in the chat's permissions menu.
A teammate in Full access runs `run_command` with no approval card and no `sandbox-exec` profile, so
its commands use the person's own permissions and can change anything the person can. It also stops
asking before it reads a web page or uses its own connectors, to read or to change things. The mode exists because a sandbox cannot nest: a harness that
opens its own profile (SwiftPM's manifest sandbox is the usual case) dies inside Muster's, so Full
access is the reliable way to build or test such a project from Muster.

Ask first and Auto keep both fences: every `run_command` waits for Run or Deny, and commands run
under Muster's profile, or under the outer sandbox when Muster itself already runs inside one. If
`sandbox-exec` is missing or will not start, Muster refuses to run shell commands rather than run
them unfenced. File tools stay inside the teammate's folder even in Full access. Sending, posting,
paying and deleting through Muster, connector tools their server marks as destructive, and connectors
lent for one message still ask the person.

A report is in scope when it shows a way to put a teammate into Full access without the person's
choice, to change its permissions from a tool, a web page, an imported teammate or another person,
to make a teammate outside Full access escape its fences, or to make an action that leaves the Mac
skip its approval. A command running with the person's own permissions in Full access is the
documented behavior of that mode, not a vulnerability.

## Out of scope

- Problems in third-party providers, models, MCP servers or brand marks. Report those to their
  owners.
- The demo crew and screenshots (`Sources/MusterCore/Demo.swift`, `docs/screenshots/`): fictional
  data for design review.

Thanks for reporting responsibly.
