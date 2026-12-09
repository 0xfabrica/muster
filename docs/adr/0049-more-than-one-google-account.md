# More than one Google account, each teammate reading one

People look after someone else's mail and calendar too (a parent's, say) and want a teammate for
it. One Google account per Mac (ADR 0021) made that impossible without mixing the two inboxes.

**One client, many accounts.** The person's own Google Cloud client signs in any number of
accounts. `GoogleLink` keeps the client id and a list of `GoogleAccount`s: each with its address,
an optional name ("Dad"), what Google granted and which apps are on. Each account's tokens live in
the Keychain under a key of its own. Sign-in always opens Google's account chooser, and an address
already here as another account is refused, so one mailbox is never two accounts.

**A teammate reads one account.** `Agent.googleAccountID` picks it; none means the first, the
person's own. The teammate's tools are those of the apps on in that account, its instructions say
whose account it is when there is more than one, and every card names the account
("Gmail · Dad"). Writes still ask in the chat (ADR 0012); nothing is sent on anyone's behalf.
Removing an account signs it out, forgets its tokens and sends its teammates back to the first.

**Nothing to redo.** A state file from before reads as one account whose tokens stay under the old
key `google-tokens`, so nobody signs in again.

**Google's side.** Every address must be a test user of the client while it is in Testing, and a
client in Testing has its sign-ins expire after 7 days. Settings says so, and that publishing the
client (unverified, for a few people, with Google's notice at sign-in) keeps them. Adding someone
else's account is done with their yes.
