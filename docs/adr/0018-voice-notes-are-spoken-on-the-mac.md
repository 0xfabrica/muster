# A voice note is spoken on the Mac, unless the person picks a provider

A teammate can answer with a short voice note, and a routine can arrive as one. The words always
stay in the chat. By default the Mac speaks them, with a voice the person can pick in Settings, and
nothing leaves the machine.

**OpenAI, only when picked.** Of the preset providers, OpenAI is the one with a documented speech
endpoint (`/audio/speech`, model `tts-1`). The others are not asked to speak. The note's text is
sent there only after the person turns that voice on, and only when an OpenAI key is already saved.
A card on every note would make a morning briefing ask for a yes each day, which is the opposite of
a briefing. If the call fails, the Mac says it instead.

The pick is the approval for those words leaving the Mac. It does not cover anything else: not the
rest of the conversation, and not another provider.
