# Visual assets

Muster draws its characters in `Sources/MusterUI/AgentAvatar.swift`. The editor offers twelve
silhouettes, twelve eye styles and twelve colors. Built-in characters default to **Flat**, with
solid fills and a pair of white eyes that lean slightly. **Plush** adds soft lighting, fur at
24 pt and above, blush and warm highlights. An explicit choice wins for either kind of character.
Imported outlines still default to Plush and use the eye placement in the imported file.

The body and eyes are cached separately. Live faces use Core Animation for blinking, looking
around and breathing. The gallery also includes imported samples and small sizes.

```sh
swift run MusterSnapshot build/snapshots/gallery.png --gallery --still
swift run MusterSnapshot build/snapshots/gallery-dark.png --gallery --still --dark
```

The app icon uses three of these characters on the macOS tile. After changing their artwork,
regenerate the PNG and the icon set.

```sh
swift run MusterSnapshot Resources/AppIcon-1024.png --icon --dark
./scripts/make-icon.sh
```
