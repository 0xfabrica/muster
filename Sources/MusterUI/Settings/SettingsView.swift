import SwiftUI

public struct SettingsView: View {
    public enum Tab: String, Hashable { case general, profile, brains, usage, storage, connectors, macApps, google, mail, x, vault, chatApps, memory, daytona, remote }
    /// The tab the window opens on; the profile sets it before opening Settings.
    @AppStorage(SettingsView.tabKey) private var storedTab: Tab = .general
    /// A fixed tab for snapshots, which must not read or write the defaults.
    private let fixedTab: Tab?
    @State private var snapshotTab: Tab = .general
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pill

    static let tabKey = "settingsTab"

    /// For snapshots: the vault opens on its cards or its addresses.
    private let showsCards: Bool
    private let showsAddresses: Bool
    /// In the main window the settings list replaces the crew, and the page uses the rest.
    private let embedded: Bool
    /// Fixed clock for the profile's year; the real clock otherwise.
    private let now: Date?
    private let onClose: () -> Void

    public init(startOn tab: Tab? = nil, showsCards: Bool = false, showsAddresses: Bool = false, embedded: Bool = false, now: Date? = nil, onClose: @escaping () -> Void = {}) {
        fixedTab = tab
        self.showsCards = showsCards
        self.showsAddresses = showsAddresses
        self.embedded = embedded
        self.now = now
        self.onClose = onClose
        _snapshotTab = State(initialValue: tab ?? .general)
    }

    private var tab: Binding<Tab> {
        fixedTab == nil ? $storedTab : $snapshotTab
    }

    @State private var query = ""

    /// Every page, in the order the list shows them, with words people search for.
    private static let pages: [(tab: Tab, title: String, symbol: String, words: String)] = [
        (.general, "General", "gearshape", "appearance theme light dark voice speech spoken"),
        (.profile, "Profile", "person.crop.circle", "name about you photo activity streak year"),
        (.brains, "Brains", "cpu", "keys api provider model openai anthropic xai deepseek chatgpt"),
        (.usage, "Usage", "chart.bar", "tokens consumption cost spend limits cache where"),
        (.storage, "Storage", "internaldrive", "disk space size files folder clear backups free"),
        (.connectors, "Connectors", "puzzlepiece.extension", "mcp servers apps tools sign in"),
        (.macApps, "Mac apps", "macwindow", "calendar reminders contacts other apps computer use accessibility"),
        (.google, "Google", "globe", "gmail calendar drive docs sheets"),
        (.mail, "Mail", "envelope", "email smtp send company address mailbox outgoing"),
        (.x, "X", "at", "x twitter posts replies social api bearer oauth content"),
        (.vault, "Vault", "key", "logins passwords cards addresses keychain"),
        (.chatApps, "Chat apps", "bubble.left.and.bubble.right", "telegram slack bot pair"),
        (.memory, "Memory", "bookmark", "shared facts crew remembers"),
        (.daytona, "Cloud computers", "cloud", "daytona linux macOS sandboxes virtual machines gpu pricing"),
        (.remote, "Remote workspaces", "server.rack", "ssh linux server vps folder key fingerprint"),
    ]

    private var shown: [(tab: Tab, title: String, symbol: String, words: String)] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return Self.pages }
        return Self.pages.filter { $0.title.lowercased().contains(needle) || $0.words.contains(needle) }
    }

    public var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                if embedded {
                    HStack {
                        Spacer()
                        ChromeButton(symbol: "chevron.left", help: "Back to the crew", action: onClose)
                            .keyboardShortcut(.cancelAction)
                    }
                    .frame(height: Theme.titleBand)
                    .padding(.horizontal, 4)
                    .background(WindowDragArea())
                }
                Text("Settings")
                    .font(Theme.title)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                SettingsSearch(text: $query)
                    .padding(.bottom, 8)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(shown, id: \.tab) { page in
                            SettingsListRow(title: page.title, symbol: page.symbol, selected: tab.wrappedValue == page.tab, pill: pill) {
                                withAnimation(Theme.page) { tab.wrappedValue = page.tab }
                            }
                        }
                        if shown.isEmpty {
                            Text("Nothing matches.")
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.tertiary)
                                .padding(.horizontal, 10)
                                .padding(.top, 6)
                        }
                    }
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.never)
            }
            .padding(.horizontal, 10)
            .padding(.top, embedded ? 0 : 14)
            .frame(width: embedded ? Theme.sidebarWidth : 200)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Theme.sidebar)
            // The first match is chosen as the person types, so Return is never needed.
            .onChange(of: query) {
                if let first = shown.first, !shown.contains(where: { $0.tab == tab.wrappedValue }) {
                    tab.wrappedValue = first.tab
                }
            }

            Rectangle().fill(Theme.hairline).frame(width: 1)

            // Each page lays itself out and scrolls if it needs to; forms already do. On a wide
            // window the page keeps a reading column in the middle.
            VStack(alignment: .leading, spacing: 0) {
                Text(Self.pages.first { $0.tab == tab.wrappedValue }?.title ?? "")
                    .font(Theme.display)
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, embedded ? 30 : 20)
                    .padding(.bottom, 2)
                page(tab.wrappedValue)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .id(tab.wrappedValue)
            .transition(.subpage(reduceMotion: reduceMotion))
            .animation(Theme.page, value: tab.wrappedValue)
            .frame(maxWidth: Theme.settingsColumn, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, embedded ? 24 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(alignment: .top) {
                if embedded { WindowDragArea().frame(height: Theme.titleBand) }
            }
        }
        .environment(\.avatarsStill, true)
        .frame(width: embedded ? nil : 780, height: embedded ? nil : 600)
        .frame(maxWidth: embedded ? .infinity : nil, maxHeight: embedded ? .infinity : nil)
        .background(Theme.canvas)
    }

    @ViewBuilder
    private func page(_ tab: Tab) -> some View {
        switch tab {
        case .general: GeneralSettings()
        case .profile: ProfileSettings(now: now)
        case .brains: BrainSettings()
        case .connectors: ConnectorsSettings()
        case .usage: UsageSettings(now: now)
        case .storage: StorageSettings()
        case .mail: MailSettings()
        case .x: XSettings()
        case .macApps: MacAppsSettings()
        case .google: GoogleSettings()
        case .vault: VaultSettings(part: showsAddresses ? .addresses : showsCards ? .cards : .logins)
        case .chatApps: ChatAppsSettings()
        case .memory: CrewMemorySettings()
        case .daytona: DaytonaSettings()
        case .remote: RemoteSettings()
        }
    }
}

/// The search at the top of the Settings list.
private struct SettingsSearch: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(Theme.Glyph.settingsSearch)
                .foregroundStyle(Theme.tertiary)
            TextField("Search settings", text: $text)
                .textFieldStyle(.plain)
                .font(Theme.rowDetail)
                .focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Theme.Glyph.settingsSearch)
                        .foregroundStyle(Theme.tertiary)
                }
                .buttonStyle(.quiet)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Theme.raised.opacity(focused ? 1 : 0.7), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// One page in the Settings list.
private struct SettingsListRow: View {
    let title: String
    let symbol: String
    let selected: Bool
    /// Shared by the rows, so the selection slides from one to the next.
    let pill: Namespace.ID
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(Theme.Glyph.settingsRow)
                    .foregroundStyle(selected ? Theme.text : Theme.secondary)
                    .frame(width: 20)
                Text(title)
                    .font(Theme.settingTitle)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Theme.selected)
                        .matchedGeometryEffect(id: "selection", in: pill)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.hover)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.quiet)
        .clickable()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
