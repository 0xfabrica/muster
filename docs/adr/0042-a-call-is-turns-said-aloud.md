# A call is turns said aloud

The person wanted to talk with a teammate, not dictate to it: say something, hear the answer, say
the next thing. macOS dictation already fills the field; it does not answer back.

**A call is the chat, spoken.** The waveform button beside the field (an empty field, a chat, no
answer running) starts one. Muster listens until the person pauses (1.3 s after the last word),
sends what it heard as an ordinary message, waits for the answer, says it, and listens again. The
words land in the chat as they always do, so a call leaves a written record and the teammate keeps
its tools, approvals and memory. One call at a time.

**Heard on the Mac.** Listening is the Mac's own speech recognition (`SFSpeechRecognizer`), on the
device whenever the Mac supports it, through the microphone with `AVAudioEngine`. It asks macOS for
the microphone and for speech recognition the first time; a no ends the call with a line that says
where to allow it. The microphone is open only while the call listens.

**Said in the voice the person picked.** The answer is said like a voice note: the person's
ElevenLabs voice, then the provider's, then the Mac's (ADR 0018), with its markdown taken out and
cut at a sentence. A spoken message carries a note the teammate reads and the bubble does not
show: answer in a few short spoken sentences, no lists, tables, links or code.

**The bar.** While a call runs, a bar floats over the top of the chat: the teammate's face, bars
that follow the person's voice in the teammate's color, what the call is doing (Listening,
Thinking, Speaking, Muted), voice settings, mute and hang up (Esc). Muted, it stops listening; the
teammate can finish what it is saying. The level is its own value, so only the bars redraw while
the person talks.

**Not now.** Interrupting the teammate mid-sentence, and a live, streaming voice model: both need a
full-duplex audio path and their own design. The turn-taking call works with every brain Muster
has, and with no extra service.

The released app is signed with the microphone entitlement the hardened runtime asks for, and its
Info.plist says why it listens.
