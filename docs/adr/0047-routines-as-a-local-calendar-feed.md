# Routines reach Calendar as a feed served on this Mac

The person wanted to see what the crew will do, and when, beside the rest of their day.

**A feed, not events.** Writing events into one of the person's calendars would put Muster's
writes into an account that syncs elsewhere, and every change of a routine would have to find and
fix its events. Instead Muster serves an iCalendar file and Calendar subscribes to it: Calendar
owns the copy, refreshes it every 15 minutes, and "Stop Showing in Calendar" leaves nothing behind.

**Only on this Mac.** The feed listens on 127.0.0.1 alone, at a fixed port kept in the state so a
subscription survives restarts, under a random path kept in the Keychain; any other path is a 404.
It is served while Muster runs; Calendar keeps the last copy when it is closed. If the port is
taken at launch the feed says so, and switching it off and on gives a new address.

**What shows.** Each daily routine is one event that repeats on its days, at its local time; a
wake-up a teammate set is one event at its moment; paused routines are left out. Repeats every few
minutes or hours stay in Muster: in a calendar they would bury the day. An event carries the
routine's title, its teammate and the first line of its instructions.
