import MusterCore
import SwiftUI

/// How Muster looks and sounds on this Mac.
struct GeneralSettings: View {
    var body: some View {
        ScrollView {
            GeneralSections()
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Theme, the menu bar icon, and which voice says a note (the Mac, unless the person picks OpenAI).
private struct GeneralSections: View {
    @Environment(AppModel.self) private var model
    @AppStorage(MenuBarIcon.key) private var showsMenuBarIcon = true
    @AppStorage(NotchIsland.key) private var showsNotchIsland = true
    @AppStorage(QuickAskPanel.shortcutKey) private var quickAskShortcutRaw = QuickAskShortcut.optionSpace.rawValue
    @State private var voices: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            SettingsLabeledGroup("Appearance") {
                SettingsMenuRow(title: "Theme", detail: "Light or dark. System follows the Mac.") {
                    AppearancePicker()
                }
                SettingsHairline()
                SettingsToggleRow(
                    title: "Menu bar icon",
                    detail: "See who is working or waiting for you from the menu bar. While it is there, closing the window keeps routines and chat apps running.",
                    isOn: $showsMenuBarIcon
                )
                SettingsHairline()
                SettingsToggleRow(
                    title: "Crew around the notch",
                    detail: "On a Mac with a notch, hover for who needs you, who is working and who answered. It opens by itself when something comes while you are in another app.",
                    isOn: $showsNotchIsland
                )
                SettingsHairline()
                SettingsMenuRow(
                    title: "Quick Ask shortcut",
                    detail: "Open a floating message field from any app to reach a teammate without switching windows."
                ) {
                    Picker("Quick Ask shortcut", selection: $quickAskShortcutRaw) {
                        ForEach(QuickAskShortcut.allCases) { option in
                            Text(option.title).tag(option.rawValue)
                        }
                    }
                    .labelsHidden()
                }
            }
            SettingsLabeledGroup("Spoken replies", detail: footer) {
                SettingsMenuRow(title: "Mac voice", detail: "Says a short reply or a routine out loud, on this Mac.") {
                    Picker("Mac voice", selection: macVoice) {
                        Text("System").tag("")
                        ForEach(voices, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                }
                SettingsHairline()
                SettingsToggleRow(title: "OpenAI voice", detail: "A more natural voice. Needs an OpenAI key in Brains.", isOn: provider)
                    .disabled(!model.canUseProviderVoice && !model.speechChoice.useProvider)
                SettingsHairline()
                SettingsMenuRow(title: "Voice", detail: "Which OpenAI voice speaks.") {
                    Picker("OpenAI voice", selection: providerVoice) {
                        ForEach(SpeechChoice.providerVoices, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .disabled(!model.speechChoice.useProvider)
                }
                SettingsHairline()
                ElevenLabsRows()
            }
        }
        // Listing the Mac's voices takes a moment; it never holds up the page.
        .task { voices = await model.macVoicesInBackground() }
    }

    private var footer: String {
        model.canUseProviderVoice
            ? "Spoken on this Mac, unless you pick OpenAI or ElevenLabs. Only the words of the note are sent, and only then."
            : "Spoken on this Mac, unless you pick an ElevenLabs voice. An OpenAI key in Brains adds OpenAI's."
    }

    private var macVoice: Binding<String> {
        Binding(
            get: { model.speechChoice.macVoice ?? "" },
            set: { name in
                var speech = model.speechChoice
                speech.macVoice = name.isEmpty ? nil : name
                model.setSpeech(speech)
            }
        )
    }

    private var provider: Binding<Bool> {
        Binding(
            get: { model.speechChoice.useProvider },
            set: { on in
                var speech = model.speechChoice
                speech.useProvider = on
                model.setSpeech(speech)
            }
        )
    }

    private var providerVoice: Binding<String> {
        Binding(
            get: { model.speechChoice.providerVoice },
            set: { name in
                var speech = model.speechChoice
                speech.providerVoice = name
                model.setSpeech(speech)
            }
        )
    }
}

/// ElevenLabs, with the person's own key: once a voice is picked, voice notes are said in it.
private struct ElevenLabsRows: View {
    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var voices: [ElevenLabs.Voice] = []
    @State private var problem: String?
    @FocusState private var keyFocused: Bool

    var body: some View {
        if model.hasElevenLabsKey {
            SettingsMenuRow(title: "ElevenLabs voice", detail: problem ?? "Voice notes in a voice from your ElevenLabs account. Only the note's words are sent.") {
                HStack(spacing: 10) {
                    Picker("ElevenLabs voice", selection: voice) {
                        Text("Off").tag(String?.none)
                        ForEach(voices) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .labelsHidden()
                    Button("Remove Key…") { Removal.key(for: "ElevenLabs") { try? model.setElevenLabsKey("") }.ask() }
                        .buttonStyle(.textLink)
                }
            }
            .task { await load() }
        } else {
            SettingsMenuRow(title: "ElevenLabs", detail: problem ?? "Paste an API key from elevenlabs.io ▸ Developers to give voice notes a natural voice. Kept in your Keychain.") {
                HStack(spacing: 8) {
                    SecureField("API key", text: $key)
                        .textFieldStyle(.plain)
                        .font(Theme.body)
                        .focused($keyFocused)
                        .padding(.horizontal, 10)
                        .frame(width: 190, height: 30)
                        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(keyFocused ? Theme.focusRing : Theme.hairlineStrong, lineWidth: 1)
                        )
                        .onSubmit(save)
                    Button("Save", action: save)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private var voice: Binding<String?> {
        Binding(
            get: { model.speechChoice.elevenLabsVoice?.id },
            set: { id in
                var speech = model.speechChoice
                speech.elevenLabsVoice = id.flatMap { id in voices.first { $0.id == id } }
                model.setSpeech(speech)
            }
        )
    }

    private func save() {
        do {
            try model.setElevenLabsKey(key)
            key = ""
            problem = nil
        } catch {
            problem = "The key could not be saved in the Keychain."
        }
    }

    private func load() async {
        do {
            voices = try await model.elevenLabsVoices()
            // The saved voice stays listed even before the account answers.
            if let saved = model.speechChoice.elevenLabsVoice, !voices.contains(saved) { voices.insert(saved, at: 0) }
            problem = nil
        } catch {
            problem = "ElevenLabs did not answer with that key. Check it, or remove it and paste it again."
        }
    }
}
