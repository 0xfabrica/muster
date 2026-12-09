# Telegram through the person's own bot

The person can talk to one teammate from Telegram while Muster is open. They create a bot with
@BotFather and paste its token in Settings ▸ Chat apps. Muster checks it with `getMe`, keeps it in
the Keychain, and long-polls `getUpdates`: nothing listens on the Mac and no server is involved.

**One chat, paired with a code.** Settings shows a six-digit code; the first private message
`/start <code>` pairs that chat. Before pairing, nothing else is read. After, messages from any
other chat, from groups, or that start with `/` are dropped without an answer, so a stranger who
finds the bot learns nothing, not even that Muster is behind it.

**A message is a message to the teammate**, exactly as if typed in Muster, and its written answer
goes back. Cards (a draft, a table, a choice) stay in Muster; the reply says there is more there.

**Nothing is approved from the chat.** When the teammate waits for an approval, the bot says so
once and the card waits on the Mac. Text sent meanwhile, even "yes", reaches the teammate as a
message and approves nothing. Anything that leaves the Mac still needs a click in Muster.

The answer to the person goes to the person's own chat, which is where they asked; that is the
only thing that leaves, and it is the reply they asked for. Disconnecting removes the token.
Slack, which needs an app of the person's own with Socket Mode, is the next step.
