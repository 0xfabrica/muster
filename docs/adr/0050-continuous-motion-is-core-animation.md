# Continuous motion is Core Animation's, never a SwiftUI timeline

With a teammate at work and the window on screen, Muster kept about a core busy: on battery, a
warm Mac and a fan for three dots and a pair of blinking eyes. Other apps animate faces like these
for nothing.

**What it was.** Measured on a visible window (`--idle-bench --onscreen`, interleaved builds):
with every animation off, 0%; with any one of them on (the dots at 12 frames a second, the eyes,
the breath, the light passing over "Thinking"), about 100%. Not proportional to what moved: each
tick of a SwiftUI `TimelineView`, and each frame of a SwiftUI `repeatForever` animation, made
SwiftUI rebuild and walk the display list of the whole window on the main thread, sidebar and
chat included. Cheaper drawing (the fur as a picture), a smaller tree (the face in a hosting view
of its own) and slower clocks (`.periodic`) did not change it; a hosting view of its own made it
worse, measured by Auto Layout on every tick.

**The rule.** Anything that moves continuously in the main window is a layer that Core Animation
moves in the window server: the moving face (`FaceView`: fur and eyes as pictures made once;
blinks, the sweep while working, the drift while idle and the breath as `CAAnimation`s), the
working dots (`PulsingDots`), the passing light (`ShimmerLabel`), a playing voice note's
wave (`LiveVoiceWave`) and the level bars beside a room member with the floor (`LiveLevelBars`:
112% of a core before, 0% after). SwiftUI changes them only
when what they show changes (a mood, the pointer moving, the text of a status line). Measured: a
working teammate 0%, a thinking one 1.7% (its seconds tick once a second).

**Keep it.** A new animation in the window starts as a layer, not as a `TimelineView` or a
`repeatForever`. One-shot transitions (a fade, a spring when something appears) stay SwiftUI's:
they end. Pictures of the window (MusterSnapshot) do not show layers that Core Animation moves,
so snapshots draw faces with the same code instead (`MusterDrawnFaces`); benches keep them live.

**The field of dots (2026-12-22).** The light behind the first launch is 72 small pictures made once, off
the main actor, and played as a discrete animation of a layer's contents. Measured on screen: 0.1% of a
core. Everywhere else the field is one still picture, and with Reduce Motion so is this one.
