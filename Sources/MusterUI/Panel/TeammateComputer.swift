import AppKit
import MusterCore
import SwiftUI

/// One optional cloud computer per teammate, styled to match the rest of the inspector panel.
/// Screens are fetched only while this tab is visible.
struct TeammateComputer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.flatSurfaces) private var flat
    let agent: Agent
    @State private var screen: NSImage?
    @State private var loading = false
    @State private var requesting: DaytonaPlatform?
    @State private var problem: String?
    @State private var expandedScreen = false
    @State private var hoveringScreen = false
    @State private var copiedID = false

    private var computer: DaytonaComputer? {
        model.daytonaComputers.first { $0.agentID == agent.id }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { model.agent(agent.id)?.daytonaEnabled ?? agent.daytonaEnabled },
            set: { enabled in
                guard var changed = model.agent(agent.id) else { return }
                changed.daytonaEnabled = enabled
                model.updateAgent(changed)
            }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let computer {
                    assigned(computer)
                } else {
                    empty
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 16)
        }
        .scrollIndicators(.never)
        .task(id: computer?.id) {
            screen = nil
            problem = nil
            if let computer, !flat, computer.toolboxURL.host?.hasSuffix(".invalid") != true {
                await refreshScreen()
            }
        }
        .sheet(isPresented: $expandedScreen) {
            if let computer {
                ComputerScreenSheet(
                    agent: agent,
                    computer: computer,
                    screen: screen,
                    loading: loading,
                    problem: problem,
                    onRefresh: { Task { await refreshScreen() } }
                )
            }
        }
        .settles($copiedID, to: false, after: 1.4)
    }

    // MARK: - Empty state

    private var empty: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Calm Apple inspector hero card
            VStack(spacing: 10) {
                Image(systemName: "desktopcomputer")
                    .font(Theme.Glyph.emptyComputer)
                    .foregroundStyle(Theme.tint(agent.tint))
                    .frame(width: 48, height: 48)
                    .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Theme.hairline, lineWidth: 1)
                    )
                VStack(spacing: 4) {
                    Text("\(agent.name)’s computer")
                        .font(Theme.settingTitle)
                        .foregroundStyle(Theme.text)
                    Text("A dedicated cloud desktop when a task needs its own OS. Local Workspace stays separate.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(16)
            .background(Theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if !model.hasDaytonaAPIKey {
                PanelGroup(title: "Daytona") {
                    PanelRow(symbol: "cloud", title: "Project", detail: "Not connected", tint: Theme.tertiary)
                    PanelDivider()
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Connect your Daytona project once in Settings to assign computers to any teammate.")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            openSettings(.daytona)
                        } label: {
                            Label("Connect Daytona", systemImage: "arrow.up.right")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PrimaryButtonStyle())
                    }
                    .padding(12)
                }
            } else {
                PanelGroup(title: "Access") {
                    HStack(spacing: 10) {
                        Image(systemName: "cloud")
                            .font(Theme.Glyph.panelRow)
                            .foregroundStyle(enabledBinding.wrappedValue ? Theme.tint(.sage) : Theme.secondary)
                            .frame(width: 18)
                        Text("Allow cloud computer")
                            .font(Theme.rowTitle)
                            .foregroundStyle(Theme.text)
                        Spacer(minLength: 6)
                        Toggle("", isOn: enabledBinding)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .labelsHidden()
                            .accessibilityLabel("Allow cloud computer for \(agent.name)")
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    PanelDivider()
                    PanelButtonRow(symbol: "slider.horizontal.3", title: "Pricing & catalog", value: "Daytona") {
                        openSettings(.daytona)
                    }
                }

                if enabledBinding.wrappedValue {
                    if !model.offersTools(to: agent) {
                        PanelGroup(title: "Brain") {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "info.circle")
                                        .font(Theme.Glyph.panelRow)
                                        .foregroundStyle(Theme.tint(.amber))
                                        .padding(.top, 1)
                                    Text("This brain is chat-only. You can still set up a computer below; switch to a brain with tools to run commands from chat.")
                                        .font(Theme.smallDetail)
                                        .foregroundStyle(Theme.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Button("Choose a brain with tools") { openSettings(.brains) }
                                    .buttonStyle(SecondaryButtonStyle())
                            }
                            .padding(12)
                        }
                    }

                    PanelSection(title: "Set up a computer") {
                        ComputerOptionRow(
                            symbol: "terminal",
                            title: "Linux sandbox",
                            detail: "On-demand · 1 core, 4 GiB · auto-deletes",
                            busy: requesting == .linux,
                            disabled: requesting != nil
                        ) {
                            request(.linux)
                        }
                        ComputerOptionRow(
                            symbol: "laptopcomputer",
                            title: "macOS desktop",
                            detail: "24h reservation · auto-renew off",
                            busy: requesting == .macOS,
                            disabled: requesting != nil
                        ) {
                            request(.macOS)
                        }
                    }

                    Text("Muster shows the cost and asks for your approval in chat before creating a computer.")
                        .font(Theme.smallDetail)
                        .foregroundStyle(Theme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
            }
        }
    }

    // MARK: - Assigned computer

    private func assigned(_ computer: DaytonaComputer) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                // Header bar
                HStack(spacing: 10) {
                    Image(systemName: computer.platform == .macOS ? "laptopcomputer" : "terminal")
                        .font(Theme.Glyph.panelRow)
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 26, height: 26)
                        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(computer.name)
                            .font(Theme.rowTitle)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        ComputerStatusPill(status: computer.status, platform: computer.platform)
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 2) {
                        Button {
                            Task { await refreshScreen() }
                        } label: {
                            Group {
                                if loading {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(Theme.Glyph.smallButton)
                                }
                            }
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 26, height: 26)
                            .background(Theme.hover.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(PressableStyle())
                        .disabled(loading)
                        .help("Refresh computer screen")

                        if screen != nil {
                            Button { expandedScreen = true } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(Theme.Glyph.smallButton)
                                    .foregroundStyle(Theme.secondary)
                                    .frame(width: 26, height: 26)
                                    .background(Theme.hover.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(PressableStyle())
                            .help("Expand screen")
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

                // Screen preview (concentric inside 12pt card with 6pt padding -> 8pt radius)
                Group {
                    if let screen {
                        Button { expandedScreen = true } label: {
                            Image(nsImage: screen)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity)
                                .overlay(alignment: .bottomTrailing) {
                                    if hoveringScreen {
                                        Label("Expand", systemImage: "arrow.up.left.and.arrow.down.right")
                                            .font(Theme.tag)
                                            .foregroundStyle(Theme.userText)
                                            .padding(.horizontal, 8)
                                            .frame(height: 22)
                                            .background(Theme.userBubble.opacity(0.85), in: Capsule())
                                            .padding(8)
                                            .transition(.opacity)
                                    }
                                }
                                .accessibilityLabel("\(agent.name)'s computer screen")
                        }
                        .buttonStyle(.plain)
                        .clickable()
                        .onHover { hoveringScreen = $0 }
                        .animation(Theme.quick, value: hoveringScreen)
                    } else {
                        VStack(spacing: 8) {
                            if loading {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "display")
                                    .font(Theme.Glyph.emptyComputer)
                                    .foregroundStyle(Theme.tertiary)
                            }
                            Text(problem ?? "Screen preview is not available yet.")
                                .font(Theme.smallDetail)
                                .foregroundStyle(problem != nil ? Theme.danger : Theme.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                            if problem != nil && !loading {
                                Button("Try again") { Task { await refreshScreen() } }
                                    .buttonStyle(.pill)
                                    .padding(.top, 2)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, minHeight: 148)
                    }
                }
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
                )
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
            }
            .background(Theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            PanelSection(title: "Details") {
                PanelRow(
                    symbol: computer.platform == .macOS ? "laptopcomputer" : "terminal",
                    title: "Platform",
                    detail: computer.platform == .macOS ? "macOS" : "Linux",
                    tint: Theme.secondary
                )
                PanelRow(symbol: "globe", title: "Region", detail: computer.regionID, tint: Theme.secondary)
                PanelRow(symbol: "clock", title: "Started", detail: MessageClock.text(computer.createdAt), tint: Theme.secondary)
                Button {
                    Pasteboard.copy(computer.sandboxID)
                    copiedID = true
                } label: {
                    PanelRow(
                        symbol: copiedID ? "checkmark" : "number",
                        title: "Sandbox",
                        detail: copiedID ? "Copied" : computer.sandboxID,
                        tint: copiedID ? Theme.tint(.sage) : Theme.secondary,
                        monospaced: false
                    )
                }
                .buttonStyle(.quiet)
                .help("Copy sandbox ID \(computer.sandboxID)")
            }

            PanelSection(title: "Actions") {
                PanelButtonRow(symbol: "terminal", title: "Use in chat", value: nil) {
                    model.send("Use your assigned \(computer.platform.rawValue) computer for this task. Keep it separate from my local Workspace.", to: agent.id)
                }
                PanelButtonRow(symbol: "slider.horizontal.3", title: "Cloud settings", value: nil) {
                    openSettings(.daytona)
                }
                ComputerDangerRow(symbol: "trash", title: "Remove computer…") {
                    model.send("Remove your assigned Daytona computer. Explain that its remote files will be deleted and wait for my approval before deleting it.", to: agent.id)
                }
            }

            Text("Separate from your local Workspace. Every remote command and deletion asks in chat.")
                .font(Theme.smallDetail)
                .foregroundStyle(Theme.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }

    // MARK: - Helpers

    private func request(_ platform: DaytonaPlatform) {
        guard requesting == nil else { return }
        requesting = platform
        Task {
            await model.requestDaytonaComputer(for: agent.id, platform: platform)
            requesting = nil
        }
    }

    private func openSettings(_ tab: SettingsView.Tab) {
        NotificationCenter.default.post(
            name: .musterShowSettings, object: nil,
            userInfo: ["tab": tab.rawValue]
        )
    }

    @MainActor
    private func refreshScreen() async {
        guard !loading else { return }
        loading = true
        problem = nil
        defer { loading = false }
        do {
            let data = try await model.daytonaScreenshot(for: agent.id)
            guard let image = NSImage(data: data) else {
                throw DaytonaError.invalidResponse
            }
            screen = image
        } catch {
            screen = nil
            problem = error.localizedDescription
        }
    }
}

/// One selectable platform option inside the Computer panel's setup list.
private struct ComputerOptionRow: View {
    let symbol: String
    let title: String
    let detail: String
    let busy: Bool
    let disabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(Theme.Glyph.panelRow)
                    .foregroundStyle(Theme.text)
                    .frame(width: 28, height: 28)
                    .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Theme.rowTitle)
                        .foregroundStyle(Theme.text)
                    Text(detail)
                        .font(Theme.smallDetail)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "chevron.right")
                        .font(Theme.Glyph.chevron)
                        .foregroundStyle(Theme.tertiary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(hovering ? Theme.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(disabled)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
    }
}

/// A destructive action row inside a panel section.
private struct ComputerDangerRow: View {
    let symbol: String
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(Theme.Glyph.panelRow)
                    .foregroundStyle(Theme.danger)
                    .frame(width: 18)
                Text(title)
                    .font(Theme.rowTitle)
                    .foregroundStyle(Theme.danger)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(Theme.Glyph.chevron)
                    .foregroundStyle(Theme.danger.opacity(0.6))
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(hovering ? Theme.danger.opacity(0.08) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
    }
}

/// Full-size screen viewer for a teammate's cloud computer.
private struct ComputerScreenSheet: View {
    let agent: Agent
    let computer: DaytonaComputer
    let screen: NSImage?
    let loading: Bool
    let problem: String?
    let onRefresh: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AgentAvatar(agent: agent, size: 24, gaze: .zero)
                VStack(alignment: .leading, spacing: 1) {
                    Text(computer.name)
                        .font(Theme.title)
                        .foregroundStyle(Theme.text)
                    Text("\(agent.name) · \(computer.regionID)")
                        .font(Theme.smallDetail)
                        .foregroundStyle(Theme.secondary)
                }
                ComputerStatusPill(status: computer.status, platform: computer.platform)
                Spacer()
                Button(action: onRefresh) {
                    if loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(loading)
                Button("Done") { dismiss() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Rectangle().fill(Theme.hairline).frame(height: 1)

            ZStack {
                if let screen {
                    Image(nsImage: screen)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(16)
                } else {
                    VStack(spacing: 10) {
                        if loading { ProgressView() }
                        Text(problem ?? "Screen preview is not available.")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.sidebar)
        }
        .frame(width: 960, height: 640)
        .sheetSurface()
    }
}
