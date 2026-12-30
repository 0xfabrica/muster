import MusterCore
import SwiftUI

/// The model a teammate runs on, as a quiet button. It opens the provider's list, which filters
/// as the person types; a name the list does not have can be used as typed.
struct ModelPickerButton: View {
    @Environment(AppModel.self) private var model
    let providerID: UUID
    @Binding var selection: String
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 4) {
                Text(model.displayModel(for: selection, providerID: providerID))
                    .font(Theme.rowDetail)
                    .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down")
                    .font(Theme.Glyph.chevron)
                    .foregroundStyle(Theme.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.quiet)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(selection.isEmpty ? "Pick a model, or type any other" : "\(selection)\nPick a model, or type any other")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ModelList(providerID: providerID, selection: $selection) { open = false }
                .environment(model)
                .popoverSurface()
        }
    }
}

private struct ModelList: View {
    @Environment(AppModel.self) private var model
    let providerID: UUID
    @Binding var selection: String
    let close: () -> Void
    @State private var query = ""
    @State private var loading = true
    @FocusState private var focused: Bool

    private var typed: String { query.trimmingCharacters(in: .whitespaces) }

    private var isChatGPTPlan: Bool { providerID == ChatGPTPlan.providerID }

    private var allNames: [String] {
        model.modelChoices(for: providerID)
    }

    private var frontierNames: [String] {
        model.frontierModelChoices(for: providerID, including: selection)
    }

    private var names: [String] {
        guard !typed.isEmpty else { return frontierNames }
        return allNames.filter { id in
            id.localizedCaseInsensitiveContains(typed)
                || displayTitle(for: id).localizedCaseInsensitiveContains(typed)
        }
    }

    private var hiddenCount: Int {
        max(0, allNames.count - frontierNames.count)
    }

    /// The names the account actually has, when the provider answered; nil before that. Only
    /// OpenAI's plan and API get the greyed-out gaps: their lists are what the person can pick from.
    private var availability: Set<String>? {
        if isChatGPTPlan {
            return model.chatGPTAvailableModelIDs
        }
        guard let config = model.provider(providerID),
              config.baseURL.host() == "api.openai.com",
              let offered = model.offeredModels[providerID], !offered.isEmpty
        else { return nil }
        return Set(offered)
    }

    private func displayTitle(for id: String) -> String {
        model.displayModel(for: id, providerID: providerID)
    }

    private func detailLine(for id: String, missing: Bool) -> String? {
        if isChatGPTPlan {
            if id == ChatGPTPlan.latestModel {
                if let first = model.offeredModels[ChatGPTPlan.providerID]?.first
                    ?? model.chatGPTLink?.availableModels?.first?.id {
                    return "Auto · currently \(displayTitle(for: first))"
                }
                return "Follows the newest model on your plan"
            }
            let tier = ChatGPTPlan.knownModel(for: id)?.minTier?.title
            if missing {
                return tier.map { "\($0) · Not on your ChatGPT plan" } ?? "Not on your ChatGPT plan"
            }
            let title = displayTitle(for: id)
            if let tier, !model.isChatGPTSignedIn {
                return title == id ? tier : "\(tier) · \(id)"
            }
            return title == id ? tier : id
        }
        if missing { return "Not in this OpenAI account" }
        let title = displayTitle(for: id)
        return title == id ? nil : id
    }

    private var canRefresh: Bool {
        guard let config = model.provider(providerID) else { return false }
        if isChatGPTPlan { return model.isChatGPTSignedIn }
        if config.requiresKey { return !model.apiKey(for: providerID).isEmpty }
        return true
    }

    /// What stands in the way of the list; a list that is there says so by itself.
    private var problem: String? {
        guard let config = model.provider(providerID) else { return nil }
        if isChatGPTPlan {
            if !model.isChatGPTSignedIn {
                return "Sign in to ChatGPT plan in Settings ▸ Brains to see your plan’s models."
            }
            return nil
        }
        if config.requiresKey && model.apiKey(for: providerID).isEmpty {
            return "Add your \(config.name) key in Settings ▸ Brains to see its models."
        }
        return nil
    }

    var body: some View {
        let names = names
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(Theme.Glyph.menuSearch)
                    .foregroundStyle(Theme.tertiary)
                TextField("Filter, or type a model name", text: $query)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .focused($focused)
                    .onSubmit {
                        let firstAvailable = names.first { availability?.contains($0) ?? true }
                        pick(firstAvailable ?? typed)
                    }
                if loading {
                    ProgressView().controlSize(.mini)
                } else if canRefresh {
                    Button {
                        loading = true
                        Task {
                            await model.loadModels(for: providerID, refresh: true)
                            loading = false
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.tertiary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .clickable()
                    .help("Refresh the list")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            if let problem {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Theme.tint(.amber))
                        .frame(width: 6, height: 6)
                    Text(problem)
                        .font(Theme.pickerDetail)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Theme.raised.opacity(0.6))
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            ScrollView {
                LazyVStack(spacing: 1) {
                    if !typed.isEmpty, !names.contains(typed) {
                        ModelRow(title: "Use “\(typed)”", detail: "A model not on the list", symbol: "return", isOn: false) { pick(typed) }
                    }
                    ForEach(names, id: \.self) { name in
                        let missing = availability.map { !$0.contains(name) } ?? false
                        ModelRow(
                            title: displayTitle(for: name),
                            detail: detailLine(for: name, missing: missing),
                            symbol: missing ? "lock" : nil,
                            isOn: name == selection,
                            isAvailable: !missing
                        ) { pick(name) }
                    }
                    if typed.isEmpty, hiddenCount > 0 {
                        Text("The newest models. Search to see all \(allNames.count).")
                            .font(Theme.pickerDetail)
                            .foregroundStyle(Theme.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                    }
                    if names.isEmpty, typed.isEmpty, !loading {
                        Text("This provider lists no models. Type the one you want.")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.tertiary)
                            .padding(12)
                    }
                }
                .padding(5)
            }
            .frame(maxHeight: 280)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 300)
        .onAppear { focused = true }
        .task {
            await model.loadModels(for: providerID, refresh: true)
            loading = false
        }
    }

    private func pick(_ name: String) {
        guard !name.isEmpty else { return }
        selection = name
        close()
    }
}

private struct ModelRow: View {
    let title: String
    let detail: String?
    let symbol: String?
    let isOn: Bool
    var isAvailable = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let highlighted = hovering && isAvailable
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol ?? "checkmark")
                    .font(Theme.Glyph.selected)
                    .foregroundStyle(highlighted ? Color.white : Theme.secondary)
                    .opacity(symbol != nil || isOn ? 1 : 0)
                    .frame(width: 12)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Theme.body).foregroundStyle(highlighted ? Color.white : Theme.text).lineLimit(1)
                    if let detail {
                        Text(detail).font(Theme.pickerDetail).foregroundStyle(highlighted ? Color.white.opacity(0.8) : Theme.tertiary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.accentColor.shown(when: highlighted), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(!isAvailable)
        .clickable(isAvailable)
        .opacity(isAvailable ? 1 : 0.45)
        .help(isAvailable ? "" : detail ?? "Not available with this sign-in")
    }
}
