# Slack over Socket Mode, the same fence as Telegram

Slack works like Telegram (ADR 0029) from an app the person creates in their own workspace, with
Socket Mode on and the `im:history` and `chat:write` scopes. Two tokens, both in the Keychain:
the app-level token (`xapp-`) opens the connection, the bot token (`xoxb-`) posts the replies.

**Socket Mode, so nothing listens on the Mac.** Muster asks `apps.connections.open` for a
WebSocket address and connects out to it. When Slack says `disconnect`, or the connection drops,
Muster asks for a new one, waiting longer after each failure.

**Every envelope is acknowledged at once**, before any answer, and answers run one after another
off the socket. Slack would otherwise send a message again while the teammate is still thinking.

**One person, paired with a code.** The first direct message `pair <code>` from a Slack user
pairs that user. Only direct messages count; channel messages, edits and anything written by a bot
(this one included, so it never answers itself) are acknowledged and dropped.

**The same answers, the same limits**: one teammate, chosen once for both chat apps; written
answers go back, cards stay in Muster, and an approval is only announced, never given.
