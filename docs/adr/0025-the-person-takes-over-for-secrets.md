# The person takes over for secrets

Some steps in another app are not the teammate's to do: a password, a card number, a code from
a phone, a captcha. `hand_over(app, task)` puts a card in the chat, "Your turn in Safari", with
the task in one sentence, a button to bring the app forward when it is open, and I'm done or
Not now.

**The teammate waits on the card**, the same way it waits for an approval, so stopping it answers
Not now. Nothing is read while the person works: there is no look in progress, and the look from
before is dropped, so the first thing after I'm done is a fresh one.

**It never learns what was typed.** The answer it gets is only that the person is done, with a
reminder not to ask. Not now tells it to say what is left and stop, rather than try another way.

**No approval of its own.** Handing over changes nothing on the Mac; the person does whatever is
done. It still needs Other apps switched on, like every computer-use tool.

**Amendment ([ADR 0058](0058-other-apps-sessions-modes-and-native-migration.md)).** Protected
controls (passwords, payment details, one-time codes, CAPTCHAs and secure fields) trigger handover
before reading values, typing or capturing. While any handover is active, observation and capture
are suspended across *all* desktop sessions — not only the calling teammate's cached look — and
prior observations are invalidated until the person finishes.
