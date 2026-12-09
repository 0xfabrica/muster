# Visual assets

Muster draws its art in code, so there are no image files to maintain.

- **Teammate avatars** are characters drawn by `Sources/MusterUI/AgentAvatar.swift`. There are six
  silhouettes (`Look`): bloom, pebble, star, drop, cloud and arch. They come in six colors (`Tint`),
  have two dark pill eyes that blink, shift while the teammate works, and squint when something
  fails.
- **The app icon** is three of those characters peeking up from the bottom of the macOS tile
  (`AppIconView.swift`). To regenerate it after changing the characters:

```sh
swift run MusterSnapshot Resources/AppIcon-1024.png --icon --dark
./scripts/make-icon.sh
```

- To review every look in every color: `swift run MusterSnapshot build/snapshots/gallery.png --gallery`.

The style rules: soft plush, never flat or outlined. Each body sits on a faint shadow, is lit from
the upper left, and has short fur inside and along its edge (fur from 24 pt up; smaller ones keep
only the light). Two dark upright pill eyes with a spark of light, a faint blush under them, no whites and no mouth;
one silhouette per character. The eyes ease toward where they look, never jump; the body breathes. The body is drawn once
and kept as a bitmap; only the eyes animate.
