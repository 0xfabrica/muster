# Google uses a client the person creates

Gmail, Calendar, Drive, Docs and Sheets are not MCP servers Muster can register with on its own.
The other connectors register a public client at each sign-in, so the app ships no client id
(ADR 0013). Google does not offer that.

Muster is something a person downloads and runs on their own Mac. They create a Desktop client in
their own Google Cloud project and paste its client id in Settings. A client secret, if that
desktop client has one, goes to the Keychain. Neither is in the repository, and nothing is shared
between people.

Sign-in is the browser, PKCE, and a loopback address on this Mac. Tokens stay in the Keychain.
Reading is free once an app is switched on. Saving a draft, adding an event or adding sheet rows
shows a card first. A draft is not sent.

The apps that are on decide which scopes are requested. Turning one on before its scopes were
granted asks the person to sign in again.
