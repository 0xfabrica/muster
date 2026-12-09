# The window stays responsive while a reply streams

Ideas taken from DeepSeek Harness's published documentation (MIT) on streaming and context cost,
restated for Muster: a reply is drawn in batches, and nothing expensive waits on the main thread
while a view is being built. Every string and limit below is our own design.

Two problems shared one symptom: a room felt slow, the words arrived in bursts, and the Mac got
warm. Neither was the model: the network answered in half a second and the core stream loop moved
eight hundred tokens in nine milliseconds.

**Windows, not tokens.** A provider sends text a token at a time; every token changed the message,
which rebuilt the whole row and re-parsed its Markdown. The reply is now collected and painted about
twenty times a second (`AppModel.streamBatch`), in a room and in a private chat alike. The first
token still shows at once, so a reply never starts on an empty bubble. Nothing else about a stream
changed: tool calls, steering, stopping and the transcript are the same.

**The Keychain never freezes a view.** `apiKey` used to read the Keychain the first time a view
asked, and macOS can answer that read with a password dialog. The dialog blocked the main thread
while the window was being built, so the app could sit with no window, and a later read could stall
a turn. Provider keys are now read once, off the main thread, when the model starts
(`preloadSecrets`); views read only that cache. Until the preload lands, "no key" is not a
conclusion, so no missing-key notice is shown. Connector and sign-in values keep reading when the
person starts an action, never from a view body. A deny or a dismissed dialog leaves the key
unavailable, and the app says so instead of hanging.

**Faces move less.** A room draws several characters at once, and each was redrawing its face
fifteen times a second whether or not anyone was looking. Faces that are decoration (a room's group,
a teammate's line in a thread) now sit still unless the pointer is on them or they are the one
speaking; a face idles at eight frames a second and works at fifteen; the typing dots and the small
working bubble follow the same idea. A teammate still breathes and blinks when it is the point.

**What we did not do.** Pausing every animation when the window is in the background: the scene
phase is not reliable for the AppKit windows Muster builds, and a wrong guess froze the characters
for good. Virtualising the conversation: rooms are short. Moving provider keys to a database: the
Keychain is the right place, it only had to be read off the main thread.

The costs are a slightly chunkier repaint (about twenty a second, invisible at reading speed) and a
short window at launch where a saved key is not yet known. A room with four teammates no longer
makes the Mac work while nobody is talking to it.
