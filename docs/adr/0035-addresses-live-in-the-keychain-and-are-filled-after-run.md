# Addresses live in the Keychain and are filled after a Run

A teammate booking a room or a delivery needs the person's address in a form. Typing it into the
chat would put it in the model's context and in `state.json`.

So an address is saved once in Settings ▸ Vault. Only its label and town stay in state, so a list
can tell Home from Office; every line goes to the Keychain. `list_addresses` shows the model the
labels and towns. `fill_address` acts on the latest look at an app, like `fill_card` (ADR 0031):
the card names which line goes to which field ("Street → textfield …"), never the lines, and
waits for Run. The lines then go from the Keychain to `agent-desktop` directly. It never sends
the form; that is a separate step the person approves.

Unlike a card, an address is not tied to sites: the person may book anywhere, and approves each
fill on its card.
