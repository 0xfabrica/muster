# Connector packages are pinned, and the browser one runs sandboxed

Connectors that run through `npx` used to name a package without a version, or with `@latest`.
Each start then ran whatever had been published most recently, so one bad or hijacked release would
run on the person's Mac with their tokens in the environment. The catalog now names an exact version
of every package, and a test fails if one loses it.

**Which version.** The newest release that is at least two weeks old when we pin it. A release that
young has had time to be noticed if it is bad; one only a day or two old has not. Moving a pin is a
deliberate change, made the same way.

**Saved connectors follow.** At launch, a connector added from the catalog before it was pinned gets
the catalog's package and version. Its other arguments (a folder, a flag the person added) stay as
they were.

**Playwright.** Its server launches a browser that will visit whatever a page, a search result or a
prompt injection points it at. Its own bundled Chromium only updates when Playwright ships, and its
launch default leaves Chromium's sandbox off. The connector therefore starts with `--browser chrome`
(the person's own Chrome, which keeps itself up to date), `--sandbox`, and `--isolated` (a profile
in memory, so pages never see the person's logins or cookies). Playwright says its server is not a
security boundary; ours is still the approval card before every browser action that is not
read-only.
