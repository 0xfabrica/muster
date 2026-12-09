# Move the traffic lights by hand instead of using a toolbar

The design puts the traffic lights, the + button and the chat title on one 52 pt line. An empty unified
`NSToolbar` gives that height for free, but on macOS 26 it lays a glass layer over the content beneath
it (and the snapshot renderer draws that layer as solid white). `WindowChrome` therefore keeps a plain
transparent title bar and re-centers the three buttons in the band whenever AppKit lays it out again.
If a macOS update breaks the repositioning, the fallback is to drop the band to the system's default
title bar height, not to bring the toolbar back.

**Update (macOS 26).** The title bar now carries a backdrop layer that frosts whatever sits under
it, and our 52 pt band put the chat header and the + button there. `WindowChrome` hides that layer,
and hides it again whenever AppKit rebuilds the title bar: after the Dock, another app, another
screen, a key change, or the layer itself turning visible. The main window is also an `NSWindow`
built by the app delegate rather than a SwiftUI `WindowGroup`, which rebuilt its title bar on its
own schedule; SwiftUI still owns Settings and the menu commands. Window ▸ Muster (⌘0) and the Dock
icon bring the window back after it is closed.
