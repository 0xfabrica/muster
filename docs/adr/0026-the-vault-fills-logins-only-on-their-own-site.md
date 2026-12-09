# The vault fills logins only on their own site

Saved logins live in two places: the site and the username in `state.json`, and the password in
the Keychain under `vault.<id>`. No model ever reads a password: not in a tool result, not in a
card, not in the transcript.

**The person types the login, not the teammate.** `ask_for_login(site)` puts a form in the chat;
what is typed goes from the field to the Keychain. The teammate hears only that it was saved, and
the username. Settings ▸ Vault lists the logins and adds or removes them.

**Filling is a step like any other**: it needs a look at the app, names the two fields on a card
("marta@… → textfield “Email”, •••••••• → securetextfield “Password”") and waits for Run. Then
Muster types the username and the password into those fields through `agent-desktop type`. The
password is read from the Keychain at that moment and passed only to the tool.

**Only on its own site.** The site is read from the browser's address field in the look: a text
field or combo box whose name says address, URL or location. The page's text, its title or a
query string never count. A login for `example.com` fills on `example.com` and its subdomains,
and nowhere else. If the address field cannot be read, nothing is filled and the teammate is told
to hand the app over (ADR 0025).

**Limits we accept.** The password is an argument to a child process for the moment it runs, so
another program of the same user could see it in the process list. The address field check
trusts the browser's accessibility tree. Cards and contact details are not in the vault yet.
