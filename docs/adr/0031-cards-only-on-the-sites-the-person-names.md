# Cards are filled only on the sites the person names, and never pay

The vault (ADR 0026) now keeps payment cards. The person adds one in Settings ▸ Vault ▸ Cards:
a name, the number, the expiry, the security code and the sites it may be used on. The number and
the code go to the Keychain as one entry; the state file keeps the name, the last four digits, the
expiry and the sites. A number that fails the Luhn check is refused, so a typo never gets saved.

**A model sees the name, "ending 4242" and the sites, nothing more.** `list_cards` says that much;
`fill_card` names a card by its name or last four digits.

**Only on the sites the person named.** A login belongs to the site it was saved for; a card can be
used on several, so the person lists them. The page's site is read from the browser's address
field exactly as for logins, and a card is filled there or on a subdomain, never elsewhere.

**Filling is not paying.** `fill_card` types the number, and the expiry and code when those fields
are given, after a card that shows "•••• 4242 → the field" and waits for Run. Pressing the pay
button is a separate `click_in_app`, with its own card, so paying always takes the person's yes
on the button itself (AGENTS.md: anything that pays needs approval in the chat).

Addresses and other details are not in the vault yet.
