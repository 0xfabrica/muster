# Drafts are cards the person sends

A teammate asked to write an email or a message calls `draft_email` or `draft_message`. The draft
shows in the chat as a card: every field (To, Cc, Subject, the text) editable in place, a status
("Ready to send", "Opened in Mail", "Copied", "Discarded") and three buttons.

**The person sends, never the teammate.** "Open in Mail" hands the draft to the default mail app as
a `mailto:` link, so the person's own account sends it after one more look; "Copy" puts it on the
clipboard for Slack, WhatsApp or anything else. This keeps ADR 0006's rule (nothing leaves the Mac
without the person's yes) without asking for mail credentials or OAuth.

**The model learns what happened.** The card goes back into later turns as one line ("I drafted an
email to … They opened it in Mail to send."), with the final text, so "did you send it?" gets a true
answer and edits the person made are not undone.

**When Gmail arrives.** A Gmail connector (once OAuth exists, ADR 0009) can add "Send from Gmail" to
the same card. The card stays the place where sending happens; the connector supplies the account.

Replies themselves are drawn as blocks (`RichBlock`): headings, lists, quotes, tables and code with
its language, token colors and a copy button. A small lexer colors code; unknown languages stay
plain rather than wrong.
