# Keys share one Keychain item

Muster kept one Keychain item per secret: each provider's key, each connector's values, each
sign-in's tokens. macOS decides per item whether an app may read it, and for an app signed without
an Apple team it remembers the exact build. Every rebuild was a new app to every item, so the
person typed the password of their Mac once or twice per saved key, on every build.

**Keys and tokens live in one item.** `KeychainSecretStore` keeps them as one JSON object under the
account `muster.keys`. It is read once per launch and kept in memory. A new build asks for one
item, however many keys there are.

**The vault stays apart.** Logins, cards and addresses (`vault.…`) keep an item each and are read
only at the moment they are typed (ADR 0026, 0031, 0035), so they are not in memory from launch.

**A failed read is never an empty item.** If the person refuses, the Keychain is locked or the item
is damaged, reads answer nil and saves throw: writing then would erase every other key. After a
refusal Muster does not ask again until something is saved or it is reopened. A save reads the item
again first, so two Musters on one Mac keep each other's keys, short of saving at the same instant.

**Old items are copied, checked, then deleted.** After launch, off the main thread, every item an
older Muster left is copied into the shared one, the shared one is read back, and only then is the
old item deleted. One that is refused or cannot be copied stays for the next launch. An older Muster
opened afterwards does not find its keys and has to be given them again.

The cost: whoever is allowed to read the item can read every key in it. They were all readable by
the same app before, so the boundary is the same, but one approval now covers them all.
