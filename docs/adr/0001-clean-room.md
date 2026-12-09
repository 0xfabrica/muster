# Reimplement from a behavior spec, never from third-party code

Muster was started after studying how a third-party macOS app behaves. The extracted bundle and its
output stay local in `teardown/` and are git-ignored. Code in `Sources/` is written from that
behavior spec and our own design, so the project can be MIT-licensed and published without carrying
anyone else's code, assets or private APIs.
