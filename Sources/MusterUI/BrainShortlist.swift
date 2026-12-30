import MusterCore
import SwiftUI

/// The brain a teammate runs on, picked from the card under its name. A short list for most days,
/// and a search over every model of every provider that is ready: typing replaces the list, so
/// there is no row that looks like a model and is not one.
struct BrainShortlist: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let close: () -> Void
    @State private var query: String
    @State private var highlighted: BrainChoice.ID?
    @State private var searching = false
    @FocusState private var focused: Bool

    init(agent: Agent, query: String = "", close: @escaping () -> Void) {
        self.agent = agent
        self.close = close
        _query = State(initialValue: query)
    }

    private var typed: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        let live = model.agent(agent.id) ?? agent
        let own = typed.isEmpty ? model.ownBrainChoices(for: live) : []
        let others = typed.isEmpty ? model.otherBrainChoices(for: live, brand: \.brand) : []
        let results = typed.isEmpty ? [] : model.brainChoices(matching: typed, for: live)
        let shown = own + others + results
        VStack(alignment: .leading, spacing: 0) {
            search(live: live, shown: shown)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if typed.isEmpty {
                            header(model.provider(live.providerID)?.name ?? "In use").padding(.top, -4)
                            ForEach(own) { row($0, live: live, detail: false) }
                            if !others.isEmpty {
                                header("Other providers")
                                ForEach(others) { row($0, live: live, detail: true) }
                            }
                        } else if results.isEmpty {
                            Text(searching ? "Looking…" : "No model matches “\(typed)”.")
                                .font(Theme.field).foregroundStyle(Theme.secondary)
                                .padding(.horizontal, 8)
                                .frame(height: Theme.Header.row)
                        } else {
                            ForEach(results) { row($0, live: live, detail: true) }
                        }
                    }
                    .padding(6)
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: Theme.Header.list)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: highlighted) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            SwitchCost(agentID: agent.id)
        }
        .onAppear { focused = true }
        .onChange(of: typed) { highlighted = nil }
        // The other providers are asked only once the person looks past the short list.
        .task(id: typed.isEmpty) {
            guard !typed.isEmpty else { return }
            searching = true
            await model.loadBrainChoices(for: live)
            searching = false
        }
    }

    private func search(live: Agent, shown: [BrainChoice]) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(Theme.Glyph.menuSearch)
                .foregroundStyle(Theme.tertiary)
                .frame(width: 16)
            TextField("Search all models", text: $query)
                .textFieldStyle(.plain)
                .font(Theme.field)
                .focused($focused)
                .focusEffectDisabled()
                .onSubmit {
                    let choice = shown.first { $0.id == highlighted } ?? (typed.isEmpty ? nil : shown.first)
                    if let choice { pick(choice, live: live) } else if typed.isEmpty { close() }
                }
                .onKeyPress(.downArrow) { move(1, in: shown) }
                .onKeyPress(.upArrow) { move(-1, in: shown) }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
    }

    private func header(_ text: String) -> some View {
        Text(text)
            .font(Theme.menuSection).foregroundStyle(Theme.tertiary)
            .padding(.leading, 8).padding(.top, 9).padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ choice: BrainChoice, live: Agent, detail: Bool) -> some View {
        let title = model.displayModel(for: choice.name, providerID: choice.provider.id)
        // "Latest free · OpenCode" says its provider already.
        let provider = detail && !title.localizedCaseInsensitiveContains(choice.provider.name) ? choice.provider.name : nil
        return BrainRow(
            title: title, detail: provider,
            mark: choice.provider.brand.flatMap { BrandImages.menuImage(for: $0) },
            isOn: isOn(choice, live), isLit: highlighted == choice.id
        ) { pick(choice, live: live) }
            .onHover { inside in
                if inside { highlighted = choice.id } else if highlighted == choice.id { highlighted = nil }
            }
            .id(choice.id)
    }

    private func isOn(_ choice: BrainChoice, _ live: Agent) -> Bool {
        choice.provider.id == live.providerID && choice.name == live.model
    }

    private func pick(_ choice: BrainChoice, live: Agent) {
        if !isOn(choice, live) { model.selectBrain(for: live.id, providerID: choice.provider.id, model: choice.name) }
        close()
    }

    private func move(_ step: Int, in shown: [BrainChoice]) -> KeyPress.Result {
        guard !shown.isEmpty else { return .handled }
        let now = shown.firstIndex { $0.id == highlighted }
        let next = now.map { min(max($0 + step, 0), shown.count - 1) } ?? (step > 0 ? 0 : shown.count - 1)
        highlighted = shown[next].id
        return .handled
    }
}

/// What switching costs. Measuring reads the whole conversation, so it is done once, when the card
/// opens, and not with every piece of a reply that streams in behind it.
private struct SwitchCost: View {
    @Environment(AppModel.self) private var model
    let agentID: UUID
    @State private var impact: BrainSwitchImpact?

    var body: some View {
        Group {
            if let impact, impact.isSignificant {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                Text("Switching re-reads ~\(UsageSettings.short(impact.tokens)) tokens")
                    .font(Theme.caption).foregroundStyle(Theme.tertiary)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .help("Another brain starts without this chat's prompt cache. Compact Now, in the … menu, makes it smaller.")
            }
        }
        .onAppear { impact = model.brainSwitchImpact(for: agentID) }
    }
}

/// One line of the card, lit in the accent color under the pointer or the arrow keys, as a menu's is.
private struct BrainRow: View {
    let title: String
    let detail: String?
    let mark: NSImage?
    let isOn: Bool
    let isLit: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Group {
                    if let mark {
                        Image(nsImage: mark).renderingMode(mark.isTemplate ? .template : .original)
                    } else {
                        Image(systemName: "cpu").font(Theme.Glyph.menuRow)
                    }
                }
                .foregroundStyle(isLit ? Color.white : Theme.secondary)
                .frame(width: 16)
                Text(title).font(Theme.field).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(isLit ? Color.white : Theme.text)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail).font(Theme.caption).lineLimit(1)
                        .foregroundStyle(isLit ? Color.white.opacity(0.8) : Theme.tertiary)
                }
                if isOn {
                    Image(systemName: "checkmark").font(Theme.Glyph.menuCheck)
                        .foregroundStyle(isLit ? Color.white : Theme.text)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: Theme.Header.row)
            .background(Color.accentColor.shown(when: isLit), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .clickable()
        .accessibilityLabel([title, detail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
