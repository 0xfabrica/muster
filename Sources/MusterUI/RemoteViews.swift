import MusterCore
import SwiftUI

/// Where a step in a remote workspace runs: on every card and line of one, so it is never taken for a
/// step on this Mac.
struct RemotePlaceLabel: View {
    let step: RemoteStep

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "server.rack").font(Theme.Glyph.cardLine)
            Text(step.name).fontWeight(.medium)
            Text(step.destination.root).foregroundStyle(Theme.tertiary).truncationMode(.middle)
        }
        .font(Theme.smallDetail)
        .foregroundStyle(Theme.secondary)
        .lineLimit(1)
        .help([step.server, step.fingerprint].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("In the remote workspace \(step.name), folder \(step.destination.root)")
    }
}

/// How a remote workspace stands: a dot and a word, in the same room whichever it is.
struct RemoteStatusLabel: View {
    let status: RemoteStatus

    private var word: String {
        switch status {
        case .disconnected: "Not connected"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .lost: "Connection lost"
        }
    }

    private var tint: Color {
        switch status {
        case .connected: Theme.tint(.sage)
        case .lost: Theme.danger
        case .disconnected, .connecting: Theme.tertiary
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(word)
        }
        .font(Theme.rowDetail)
        .foregroundStyle(Theme.secondary)
        .accessibilityElement(children: .combine)
    }
}

/// The exact text a yes is for. All of it is here: long ones scroll and say how long they are, and
/// nothing is cut or folded.
struct ExactText: View {
    let text: String
    var isDiff = false

    private static let shownWhole = 14

    var body: some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let long = lines.count > Self.shownWhole || text.count > 1_400
        VStack(alignment: .leading, spacing: 0) {
            if long {
                ScrollView(.vertical) { rows(lines) }
                    .frame(height: Theme.Remote.exactHeight)
                Text("\(lines.count) lines. Scroll to read them all.")
                    .font(Theme.smallDetail)
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            } else {
                rows(lines)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func rows(_ lines: [Substring]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(lines.indices, id: \.self) { row in
                let line = lines[row]
                Text(line.isEmpty ? " " : String(line))
                    .font(isDiff ? Theme.codeSmall : Theme.codeFont)
                    .foregroundStyle(color(of: line))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 1)
                    .background { wash(of: line) }
                    .accessibilityLabel(spoken(line))
            }
        }
        .textSelection(.enabled)
        .padding(.vertical, 7)
    }

    private func color(of line: Substring) -> Color {
        guard isDiff else { return Theme.text }
        return line.hasPrefix("@@") || line.hasPrefix("\\") ? Theme.tertiary : line.hasPrefix("+") ? Theme.added : line.hasPrefix("-") ? Theme.removed : Theme.secondary
    }

    /// The band behind a line that goes or comes; none behind the rest.
    @ViewBuilder
    private func wash(of line: Substring) -> some View {
        if isDiff, let mark = line.first, mark == "+" || mark == "-" {
            Rectangle().fill((mark == "+" ? Theme.added : Theme.removed).opacity(Theme.Render.diffWash))
        }
    }

    private func spoken(_ line: Substring) -> String {
        guard isDiff, let mark = line.first, mark != "@", mark != "\\" else { return String(line) }
        return (mark == "+" ? "Added: " : mark == "-" ? "Removed: " : "") + line.dropFirst()
    }
}

/// Every value a step is sent with, by name. None is cut.
struct RemoteStepValues: View {
    let details: [RemoteStep.Detail]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 5) {
            ForEach(details, id: \.self) { detail in
                GridRow {
                    Text(detail.label).font(Theme.smallDetail).foregroundStyle(Theme.secondary)
                    Text(detail.value)
                        .font(Theme.codeSmall)
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// The part of a card that is about a step in a remote workspace: what, where, and what became of it.
struct RemoteStepDetail: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let activity: Activity
    let step: RemoteStep
    let agentID: UUID
    @State private var asking = false

    private var isConnected: Bool { model.remoteStatus(of: step.destination.workspaceID) == .connected }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            RemotePlaceLabel(step: step)
            if activity.kind == .command || step.details == nil, !step.subject.isEmpty { ExactText(text: step.subject) }
            if let details = step.details, !details.isEmpty { RemoteStepValues(details: details) }
            if let preview = step.preview { ExactText(text: preview, isDiff: true) }
            switch activity.status {
            case .waiting: question
            case .running:
                Text("Sent. Waiting for the workspace to say how it ended.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
            case .failed, .done, .denied:
                if let output = activity.output, !output.isEmpty {
                    Text(output)
                        .font(Theme.rowDetail)
                        .foregroundStyle(activity.status == .failed ? Theme.danger : Theme.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if step.canBeAsked { doubt }
            }
        }
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let reason = activity.reason, !reason.isEmpty {
                // Its words, said to be its words: what will be done is above.
                Text("\(activity.restores == nil ? "\(model.agent(agentID)?.name ?? "It") says: " : "")\(reason.sentenceStart)")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Text("Once, by \(step.expiresAt.formatted(date: .omitted, time: .shortened))")
                    .font(Theme.smallDetail)
                    .foregroundStyle(Theme.tertiary)
                    .help("The yes is for this step alone, in this workspace, and stops counting then.")
                Spacer(minLength: 8)
                Button("Deny") { model.resolveApproval(message.id, approve: false) }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Deny (⌥⌘⌫)")
                Button(label) { model.resolveApproval(message.id, approve: true) }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityHint("Runs once in \(step.name)")
            }
        }
    }

    private var label: String {
        if activity.restores != nil { return "Put Back" }
        return switch activity.kind {
        case .command: "Run"
        case .write, .edit: "Save"
        default: "Allow"
        }
    }

    private var doubt: some View {
        HStack(spacing: 8) {
            Text(isConnected ? "Asking does not run it again." : "Connect \(step.name) to ask how it ended.")
                .font(Theme.smallDetail)
                .foregroundStyle(Theme.tertiary)
            Spacer(minLength: 8)
            Button(isConnected ? "Ask How It Ended" : "Connect") {
                asking = true
                Task {
                    if isConnected {
                        await model.askAboutStep(message.id, of: agentID)
                    } else {
                        try? await model.connectRemoteWorkspace(step.destination.workspaceID)
                    }
                    asking = false
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(asking)
        }
    }
}

/// Under the message field of a teammate in a remote workspace: where it works and how that stands.
struct RemoteFooter: View {
    @Environment(AppModel.self) private var model
    let place: RemoteDestination
    let compact: Bool
    @State private var hovering = false

    var body: some View {
        let status = model.remoteStatus(of: place.workspaceID)
        let name = model.remoteWorkspaces.first { $0.id == place.workspaceID }?.name ?? "Remote workspace"
        Menu {
            Section("\(name) · \(place.root)") {
                if status == .connected {
                    Button("Disconnect") { model.disconnectRemoteWorkspace(place.workspaceID) }
                } else {
                    Button("Connect") { Task { try? await model.connectRemoteWorkspace(place.workspaceID) } }
                        .disabled(status == .connecting)
                }
                Button("Remote Workspaces…") {
                    NotificationCenter.default.post(
                        name: .musterShowSettings, object: nil, userInfo: ["tab": SettingsView.Tab.remote.rawValue]
                    )
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "server.rack").font(Theme.Glyph.footerMenu)
                Text(compact ? name : "\(name) · \(place.root)").lineLimit(1).truncationMode(.middle)
                RemoteStatusLabel(status: status).font(Theme.footerMenu)
            }
            .font(Theme.footerMenu)
            .foregroundStyle(hovering ? Theme.text : Theme.secondary)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Theme.hover.shown(when: hovering), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { hovering = $0 }
        .clickable()
        .help("Works in a remote workspace, not on this Mac")
    }
}

/// In a teammate's panel: where its tools act, and the way in when that is not this Mac. Apart from the
/// cloud computer below it, which is Daytona's and has permissions of its own.
struct RemotePlaceSection: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @State private var problem: String?
    @State private var tested = false
    @State private var busy = false
    @State private var confirmingRevoke = false

    private var place: RemoteDestination? { model.agent(agent.id)?.destination.remote }
    private var isHere: Bool { model.worksOnThisMac(agent.id) }
    private var workspace: RemoteWorkspace? { model.remoteWorkspaces.first { $0.id == place?.workspaceID } }

    var body: some View {
        PanelGroup(title: "Works in") {
            PanelMenuRow(symbol: isHere ? "laptopcomputer" : "server.rack", title: "Place", value: workspace?.name ?? (isHere ? "This Mac" : place == nil ? "Not chosen" : "Not set up")) {
                Button("This Mac") { point(at: nil) }
                ForEach(model.remoteWorkspaces.filter { $0.keyToForget != .removed }) { each in
                    let owner = model.agents.first { $0.id != agent.id && $0.destination.remote?.workspaceID == each.id }
                    Button("\(each.name) · \(owner.map { "\($0.name) works there" } ?? each.root)") { point(at: each.id) }
                        .disabled(owner != nil)
                }
                Divider()
                Button("Remote Workspaces…") { openSettings() }
            }
            if let place { remote(place) }
            if let problem = problem ?? model.destinationProblem(of: agent.id)?.localizedDescription ?? lost {
                PanelDivider()
                Text(problem)
                    .font(Theme.smallDetail)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
        .confirmationDialog("Revoke this Mac's key for \(workspace?.name ?? "the workspace")?", isPresented: $confirmingRevoke, titleVisibility: .visible) {
            Button("Revoke Key", role: .destructive) { attempt { try model.revokeRemoteKey(for: $0) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Muster deletes its private half and cannot connect until it has a new one. Take the public line off the server too.")
        }
    }

    private var lost: String? {
        guard let place, case let .lost(why) = model.remoteStatus(of: place.workspaceID) else { return nil }
        return why
    }

    @ViewBuilder
    private func remote(_ place: RemoteDestination) -> some View {
        let status = model.remoteStatus(of: place.workspaceID)
        PanelDivider()
        PanelRow(symbol: "circle.dotted", title: "Connection", detail: nil, tint: Theme.secondary) { RemoteStatusLabel(status: status) }
        PanelDivider()
        PanelRow(symbol: "folder", title: "Folder", detail: place.root, tint: Theme.secondary)
        if let workspace {
            PanelDivider()
            PanelRow(
                symbol: "network", title: "Server", subtitle: workspace.endpoint.map { "\($0.user)@\($0.host):\($0.port)" } ?? "Not set up",
                detail: nil, tint: Theme.secondary
            )
            PanelDivider()
            PanelRow(
                symbol: "touchid", title: "Fingerprint", subtitle: workspace.hostKey?.fingerprint ?? "Not trusted yet", detail: nil, tint: Theme.secondary
            )
            .help(workspace.hostKey?.fingerprint ?? "")
        }
        PanelDivider()
        HStack(spacing: 8) {
            Button(tested ? "It Works" : "Test") {
                busy = true
                problem = nil
                Task {
                    do {
                        try await model.checkRemoteWorkspace(place.workspaceID)
                        tested = true
                    } catch { problem = error.localizedDescription }
                    busy = false
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .help("Signs in and checks the workspace. Runs nothing in it")
            Spacer(minLength: 0)
            if status == .connected {
                Button("Disconnect") { model.disconnectRemoteWorkspace(place.workspaceID) }
                    .buttonStyle(SecondaryButtonStyle())
            } else {
                Button("Connect") {
                    busy = true
                    problem = nil
                    Task {
                        try? await model.connectRemoteWorkspace(place.workspaceID)
                        busy = false
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .disabled(busy)
        .padding(12)
        .settles($tested, to: false, after: 2)
        if workspace?.publicKey != nil {
            PanelDivider()
            PanelButtonRow(symbol: "key.slash", title: "Revoke Key…") { confirmingRevoke = true }
        }
        PanelDivider()
        Text("Every step asks first, reads included. Closing Muster stops what runs there.")
            .font(Theme.smallDetail)
            .foregroundStyle(Theme.tertiary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
    }

    private func point(at id: UUID?) {
        problem = nil
        do { try model.setDestination(id, for: agent.id) } catch { problem = error.localizedDescription }
    }

    private func attempt(_ change: (UUID) throws -> Void) {
        guard let place else { return }
        problem = nil
        do { try change(place.workspaceID) } catch { problem = error.localizedDescription }
    }

    private func openSettings() {
        NotificationCenter.default.post(name: .musterShowSettings, object: nil, userInfo: ["tab": SettingsView.Tab.remote.rawValue])
    }
}
