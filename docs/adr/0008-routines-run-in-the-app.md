# Routines run inside the app, and a missed run happens once

A routine is stored with its `nextRun`. While Muster is open, a 30 second timer runs every enabled
routine whose time has passed, unless its teammate is busy (it waits for the next check). A run
posts the routine's instructions into the teammate's chat as a marked message and goes through the
normal harness, so approvals, memory and handoffs all apply. When it finishes, a macOS notification
shows its first line.

We did not install a launchd agent or a login item to run routines while the app is closed. Running
a model turn needs the app's keys, state and approval UI; a headless runner would have to duplicate
all three, and a command waiting for approval with no window to approve it in helps no one.

If routines were missed while the app was closed, each one runs once at the next check, then counts
forward from now. A teammate that missed twelve hourly sweeps does one sweep, not twelve.

Teammates create routines themselves with `schedule_routine` when asked for something recurring. The
person can add, edit, pause, run or delete them in the routines panel.

**A server runs its own (2026-12-30).** Muster Server has the keys, the state and a card that waits for a yes, so what ruled out a
runner without a window does not hold there (ADR 0078). A routine belongs to one place, a Mac or one server
(`Routine.owner`), and only that place runs it. On a server its owner sets them; a teammate there cannot yet.
