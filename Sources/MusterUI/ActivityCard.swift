import AppKit
import MusterCore
import SwiftUI

/// What a teammate did, or wants to do, with its tools. Commands and (unless trusted) web reads
/// wait here for a yes or a no.
struct ActivityCard: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let activity: Activity
    /// Whose workspace the activity happened in.
    let agentID: UUID
    @State private var expanded = false
    @State private var inspecting = false
    @State private var showsRoutines = false
    @State private var hoveringRoutine = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var symbol: String {
        switch activity.kind {
        case .command: "terminal"
        case .web: "globe"
        case .read: "doc.text"
        case .write: "square.and.pencil"
        case .edit: "pencil.line"
        case .search: "magnifyingglass"
        case .git: "arrow.triangle.branch"
        case .list: "folder"
        case .remember: "bookmark"
        case .forget: "bookmark.slash"
        case .schedule: activity.routineChange == .paused ? "pause.circle" : "clock"
        case .unschedule: "clock.badge.xmark"
        case .connector: "puzzlepiece.extension"
        case .skill: "book.closed"
        case .macApp: MacApp.allCases.first { $0.name == activity.app }?.symbol ?? "app"
        case .google: GoogleApp.allCases.first { $0.name == activity.app }?.symbol ?? "globe"
        case .openApps: "macwindow.on.rectangle"
        case .lookAt: "eye"
        case .operate: "cursorarrow.click.2"
        case .handOver: "hand.raised"
        case .loginRequest, .fillLogin: "key"
        case .fillCard: "creditcard"
        case .fillAddress: "house"
        case .backup: "arrow.triangle.2.circlepath"
        case .picture: "photo"
        case .roomPost: "bubble.left.and.bubble.right"
        case .cloudComputer: "cloud"
        }
    }

    private var title: String {
        let waiting = activity.status == .waiting
        if let step = activity.remote, activity.status != .done { return remoteTitle(step, waiting: waiting) }
        return switch activity.kind {
        case .command:
            if activity.jobID != nil, activity.jobLine == true {
                "\(activity.subject) · \(activity.jobEnding ?? "Ended")"
            } else if activity.jobID != nil {
                activity.jobEnding ?? (activity.status == .running ? "Running in the background" : "Ran in the background")
            } else {
                waiting ? "Wants to run a command" : "Ran a command"
            }
        case .web: waiting ? "Wants to read a page" : "Read a page"
        case .read: "Read \(fileName)"
        case .write: "Wrote \(fileName)"
        case .edit: "Edited \(fileName)"
        case .search: "Searched for “\(activity.subject)”"
        case .git:
            switch activity.subject {
            case "log": "Read the git log"
            case "diff": "Read the git diff"
            case "show": "Inspected a git commit"
            case "branches": "Listed git branches"
            default: "Checked git status"
            }
        case .list: "Looked in \(activity.subject.isEmpty ? "the workspace" : activity.subject)"
        case .remember: activity.output == nil ? "Remembered: \(activity.subject)" : "Saved for the whole crew: \(activity.subject)"
        case .forget: "Forgot: \(activity.subject)"
        case .schedule:
            "\(activity.routineChange?.rawValue.capitalized ?? "Scheduled") \(activity.subject)"
                + ((activity.output ?? "").isEmpty ? "" : " · \(activity.output ?? "")")
        case .unschedule: "Cancelled \(activity.subject)"
        case .connector:
            (waiting ? "Wants to use " : "Used ") + (activity.app ?? "a connected app")
        case .skill: "Followed the skill \(activity.subject)"
        case .macApp:
            // Reads are one line; an addition names the app and shows what it adds below.
            isAddition ? (waiting ? "Wants to use " : "Used ") + (activity.app ?? "a Mac app") : activity.subject
        case .google:
            googleAddition ? (waiting ? "Wants to use " : "Used ") + (activity.app ?? "Google") : activity.subject
        case .openApps: activity.subject
        case .lookAt:
            if let consent = activity.desktopConsent {
                consent.cardTitle(waiting: waiting)
            } else {
                (waiting ? "Wants to look at " : "Looked at ") + (activity.app ?? "an app")
            }
        case .operate: (waiting ? "Wants to act in " : "Acted in ") + (activity.app ?? "an app")
        case .handOver: (waiting ? "Your turn in " : "You took over ") + (activity.app ?? "an app")
        case .loginRequest: (waiting ? "Wants a login for " : "A login for ") + activity.subject
        case .fillLogin: (waiting ? "Wants to fill your login in " : "Filled your login in ") + (activity.app ?? "an app")
        case .fillCard: (waiting ? "Wants to fill a card in " : "Filled a card in ") + (activity.app ?? "an app")
        case .backup: "Answered with \(activity.subject)" + (activity.reason.map { ": \($0)" } ?? "")
        case .picture: waiting ? "Wants to make a picture" : activity.status == .running ? "Making a picture" : activity.status == .done ? "Made a picture" : "Picture not made"
        case .roomPost: "Posted in \(activity.app ?? "a room")"
        case .fillAddress: (waiting ? "Wants to fill an address in " : "Filled an address in ") + (activity.app ?? "an app")
        case .cloudComputer:
            activity.subject.hasPrefix("Run remote command: ")
                ? (waiting ? "Wants to run a remote command" : "Ran a remote command")
                : activity.subject
        }
    }

    /// A step in a remote workspace, before it is done or when it was not: what it wants, or what
    /// is known of it. Never as done.
    private func remoteTitle(_ step: RemoteStep, waiting: Bool) -> String {
        let (what, then): (String, String) = switch activity.kind {
        case .command: ("run a command", "run a command")
        case .read: ("read a file", "read a file")
        case .write: activity.restores != nil ? ("put a file back", "put a file back") : ("write a file", "written a file")
        case .edit: ("change a file", "changed a file")
        case .search: ("search the files", "searched the files")
        case .git: ("read the git \(activity.subject)", "read the git \(activity.subject)")
        default: ("look through the files", "looked through the files")
        }
        if waiting { return "Wants to \(what)" }
        if activity.status == .running { return "Asked to \(what)" }
        if activity.status == .denied { return "Did not \(what)" }
        return switch step.fate {
        case .sent, .unknown: "May have \(then)"
        case .notSent, .known: activity.commandExitCode == nil ? "Did not \(what)" : "Ran a command"
        }
    }

    private var fileName: String {
        (activity.subject as NSString).lastPathComponent
    }

    /// Cloud computer cards avoid repeating their title inside a command box: remote commands show
    /// only the command; provisioning and deletion show specs and platform clearly.
    @ViewBuilder
    private var cloudComputerDetail: some View {
        let prefix = "Run remote command: "
        if activity.subject.hasPrefix(prefix) {
            let command = String(activity.subject.dropFirst(prefix.count))
            Text(command)
                .font(Theme.codeFont)
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .lineLimit(expanded ? nil : 4)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        if let arguments = activity.arguments, !arguments.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: arguments.localizedCaseInsensitiveContains("macos") ? "laptopcomputer" : "terminal")
                    .font(Theme.Glyph.cardLine)
                    .foregroundStyle(Theme.secondary)
                Text(arguments)
                    .font(Theme.codeSmall)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private var approvalActionLabel: String {
        if let consent = activity.desktopConsent {
            return switch consent.purpose {
            case .readWindow, .captureCrop, .captureFullWindow: "Allow"
            case .sendCaptureToProvider: "Send"
            }
        }
        if activity.kind == .cloudComputer {
            let subject = activity.subject.lowercased()
            if subject.hasPrefix("create") { return "Create" }
            if subject.hasPrefix("reserve") { return "Reserve" }
            if subject.hasPrefix("delete") { return "Delete" }
            if subject.hasPrefix("run") { return "Run" }
        }
        if activity.kind == .picture { return "Make" }
        return [.command, .operate, .fillLogin, .fillCard, .fillAddress].contains(activity.kind) ? "Run" : "Allow"
    }

    @ViewBuilder
    private func desktopConsentDetailView(_ consent: DesktopConsentDetail) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            consentRow(label: "Window", value: consent.targetLine)
            consentRow(label: "Scope", value: consent.scopeSummary)
            if let provider = consent.providerLine {
                consentRow(label: "Provider", value: provider)
            }
            consentRow(label: "Duration", value: consent.durationSummary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func consentRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(Theme.caption.weight(.medium))
                .foregroundStyle(Theme.secondary)
                .frame(width: 60, alignment: .leading)
            Text(value)
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A connector call: the tool it runs as a chip, then the arguments it was given.
    private var connectorDetail: some View {
        VStack(alignment: .leading, spacing: 9) {
            // An event preview already says what the line would.
            if !activity.subject.isEmpty, activity.arguments.flatMap({ EventPreview(json: $0) }) == nil {
                Text(activity.subject)
                    .font(Theme.codeSmall)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            if let arguments = activity.arguments, !arguments.isEmpty {
                // What it will add, read like the thing itself: an event as an event, anything
                // else as labeled lines. Raw arguments only when they are not an object.
                if let event = EventPreview(json: arguments) {
                    EventPreviewCard(event: event)
                } else if let fields = ArgumentFields.parse(arguments), !fields.isEmpty {
                    FieldList(fields: fields, expanded: expanded) { expanded.toggle() }
                } else {
                    Button {
                        expanded.toggle()
                    } label: {
                        Text(arguments)
                            .font(Theme.codeSmall)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(expanded ? nil : 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.quiet)
                    .textSelection(.enabled)
                    .help(expanded ? "Show less" : "Show more")
                }
            }
        }
    }

    /// A Mac app call that adds something, as opposed to one that only reads. Additions carry
    /// what they add, for the person to check before allowing it.
    private var isAddition: Bool {
        activity.kind == .macApp && activity.arguments != nil
    }

    private var googleAddition: Bool {
        activity.kind == .google && activity.arguments != nil
    }

    /// The verb steps back so what it was done to reads first. A search names its first terms and
    /// counts the rest; resting on it shows the whole pattern.
    private var quietTitle: Text {
        func line(_ verb: String, _ subject: String) -> Text {
            Text("\(verb) ") + Text(subject).foregroundStyle(Theme.secondary)
        }
        switch activity.kind {
        case .search:
            let terms = Activity.searchTerms(activity.subject)
            let more = terms.count > 3 ? Text("  +\(terms.count - 3)") : Text("")
            return line("Searched", terms.prefix(3).joined(separator: ", ")) + more
        case .read: return line("Read", fileName)
        case .list: return line("Looked in", activity.subject.isEmpty ? "the workspace" : activity.subject)
        default: return Text(title).foregroundStyle(Theme.secondary)
        }
    }

    /// Quiet one-liners for file work and reads; full cards for anything that adds or reaches out.
    private var isCompact: Bool { activity.isQuiet }

    var body: some View {
        if let app = activity.desktopHistoryApp {
            VStack(alignment: .leading, spacing: 0) {
                DesktopHistoryRow(title: activity.desktopHistoryLabel, icon: symbol,
                                  detail: app, status: activity.status, open: expanded) {
                    expanded.toggle()
                }
                if expanded {
                    VStack(alignment: .leading, spacing: 8) {
                        if let consent = activity.desktopConsent {
                            desktopConsentDetailView(consent)
                        } else {
                            Text(activity.subject).font(Theme.rowDetail).foregroundStyle(Theme.text)
                        }
                        if let output = activity.output, !output.isEmpty {
                            HStack {
                                Text("Activity log").font(Theme.cardHeader).foregroundStyle(Theme.secondary)
                                Spacer()
                                RenderAction(title: "Inspect", icon: "magnifyingglass", showTitle: true) { inspecting = true }
                            }
                            .sheet(isPresented: $inspecting) {
                                CodeReader(title: app, language: nil, source: output)
                            }
                            Text(output).font(Theme.codeSmall).foregroundStyle(Theme.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .lineLimit(4)
                        }
                    }
                    .textSelection(.enabled)
                    .padding(Theme.Render.inset)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: Theme.cardWidth, alignment: .leading)
            .animation(reduceMotion ? nil : Theme.Render.transition, value: expanded)
        } else if activity.restoredFrom != nil {
            // The person's Restore, as a line: undoable in turn.
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(Theme.Glyph.cardLine)
                    Text("Restored \(fileName) to before that step")
                        .font(Theme.rowDetail)
                    RestoreButton(message: message, activity: activity, agentID: agentID, label: "Undo")
                }
                if let output = activity.output {
                    Text(output)
                        .font(Theme.meta)
                        .foregroundStyle(Theme.secondary)
                        .padding(.leading, 18)
                }
            }
            .foregroundStyle(Theme.tertiary)
            .padding(.leading, 4)
        } else if activity.kind == .write, activity.status == .done,
           let file = try? model.localWorkspace(for: agentID)?.resolve(activity.subject),
           FileManager.default.fileExists(atPath: file.path) {
            VStack(alignment: .leading, spacing: 4) {
                FileCard(url: file)
                RestoreButton(message: message, activity: activity, agentID: agentID, label: "Restore")
                    .padding(.leading, 4)
            }
        } else if activity.status == .done, let output = activity.remote?.preview ?? activity.output, !output.isEmpty,
                  activity.kind == .edit || (activity.kind == .git && ["diff", "show"].contains(activity.subject)) {
            VStack(alignment: .leading, spacing: 4) {
                CodeBlock(language: "diff", code: output, title: title).equatable()
                if let step = activity.remote { RemotePlaceLabel(step: step).padding(.leading, 4) }
                if activity.kind == .edit {
                    RestoreButton(message: message, activity: activity, agentID: agentID, label: "Restore")
                        .padding(.leading, 4)
                }
            }
            .frame(maxWidth: Theme.cardWidth, alignment: .leading)
        } else if activity.kind == .picture, activity.status == .done, let files = activity.files {
            StepMedia(files: files, caption: activity.subject)
                .frame(maxWidth: Theme.cardWidth, alignment: .leading)
                .help(activity.subject)
        } else if activity.kind == .connector, [.running, .done, .failed].contains(activity.status) {
            VStack(alignment: .leading, spacing: 6) {
                ConnectorLine(activity: activity)
                if let files = activity.files { StepMedia(files: files) }
            }
            .frame(maxWidth: Theme.cardWidth, alignment: .leading)
        } else if Self.runsInALine(activity) {
            let root = activity.kind == .command ? model.localWorkspace(for: agentID)?.root : nil
            RunLine(activity: activity, place: activity.remote?.name, shown: root.map { Activity.command(activity.subject, shownIn: $0) } ?? activity.subject)
        } else if (activity.kind == .schedule || activity.kind == .unschedule), activity.status == .done {
            // Routine created, edited, paused, resumed or cancelled: centered quiet divider, clickable to inspect routines.
            let verb: String = switch (activity.kind, activity.routineChange) {
            case (.unschedule, _): "Cancelled routine"
            case (_, .paused): "Paused routine"
            case (_, .resumed): "Resumed routine"
            case (_, .edited): "Updated routine"
            case (_, .scheduled), (_, nil): "Scheduled routine"
            }
            Button {
                showsRoutines = true
            } label: {
                HStack(spacing: 5) {
                    Text(verb)
                    Image(systemName: symbol).font(Theme.Glyph.cardLine)
                    Text(activity.subject)
                        .foregroundStyle(hoveringRoutine ? Theme.text : Theme.text.opacity(0.9))
                        .fontWeight(.medium)
                    if let when = activity.output, !when.isEmpty {
                        Text("· \(when)")
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Theme.hover.shown(when: hoveringRoutine), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.quiet)
            .onHover { hoveringRoutine = $0 }
            .animation(Theme.quick, value: hoveringRoutine)
            .clickable()
            .help("Manage routines")
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .sheet(isPresented: $showsRoutines) {
                if let agent = model.agent(agentID) {
                    RoutinesSheet(agent: agent)
                }
            }
            .accessibilityElement(children: .combine)
        } else if isCompact {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(Theme.Glyph.cardLine)
                    .frame(width: Theme.Render.stepIcon)
                quietTitle
                    .font(Theme.rowDetail)
                    .lineLimit(2)
                    .help(activity.kind == .search ? activity.subject : "")
                if let step = activity.remote { RemotePlaceLabel(step: step) }
                // Show only finds a file that is still there.
                if activity.kind == .write, let file = try? model.localWorkspace(for: agentID)?.resolve(activity.subject),
                   FileManager.default.fileExists(atPath: file.path) {
                    Button("Show") { reveal() }
                        .buttonStyle(.textLink)
                }
                if activity.kind == .write || activity.kind == .edit {
                    RestoreButton(message: message, activity: activity, agentID: agentID, label: "Restore")
                }
            }
            .foregroundStyle(Theme.tertiary)
            .padding(.leading, 4)
            .frame(minHeight: Theme.Render.stepLine)
        } else {
            card
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                if activity.kind == .connector, let connector = model.connectors.first(where: { $0.name == activity.app }) {
                    ConnectorIcon(connector: connector, size: 16)
                } else {
                    Image(systemName: symbol)
                        .font(Theme.Glyph.cardHeader)
                        .foregroundStyle(Theme.secondary)
                }
                Text(title)
                    .font(activity.status == .waiting ? Theme.cardTitle : Theme.cardHeader)
                    .foregroundStyle(activity.status == .waiting ? Theme.text : Theme.secondary)
                Spacer(minLength: 8)
                if let job = activity.jobID, activity.status == .running {
                    // A job runs beside the conversation: how long so far, and the person's Stop.
                    Text(message.createdAt, style: .timer)
                        .font(Theme.timestamp)
                        .foregroundStyle(Theme.tertiary)
                    Button("Stop") { model.stopJob(job) }
                        .buttonStyle(.pill)
                        .help("Stop \(job) and everything it started")
                } else if let fate = activity.remote?.fate, activity.status == .failed, fate == .sent || fate == .unknown {
                    Text("Not known").font(Theme.rowDetail).foregroundStyle(Theme.tint(.amber))
                } else if activity.jobID == nil || activity.status == .waiting {
                    StatusBadge(status: activity.status, handOver: activity.kind == .handOver)
                }
            }

            if let step = activity.remote {
                RemoteStepDetail(message: message, activity: activity, step: step, agentID: agentID)
            } else if activity.kind == .loginRequest {
                if activity.status == .waiting {
                    if let reason = activity.reason, !reason.isEmpty {
                        Text(reason.sentenceStart).font(Theme.rowDetail).foregroundStyle(Theme.secondary)
                    }
                    LoginForm(site: activity.subject, cardID: message.id)
                } else if let output = activity.output {
                    Text(output).font(Theme.rowDetail).foregroundStyle(Theme.secondary)
                }
            } else if activity.kind == .connector || isAddition || googleAddition || activity.kind == .fillLogin || activity.kind == .fillCard || activity.kind == .fillAddress {
                connectorDetail
            } else if activity.kind == .handOver {
                Text(activity.subject)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                if activity.status == .waiting {
                    Text("Take your time. \(model.agent(agentID)?.name ?? "Your teammate") waits and won't see what you type.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                }
            } else if activity.kind == .cloudComputer {
                cloudComputerDetail
            } else if let consent = activity.desktopConsent {
                desktopConsentDetailView(consent)
            } else if activity.kind == .picture {
                Text(activity.subject)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if activity.kind != .edit,
                      !(activity.kind == .lookAt && activity.subject.caseInsensitiveCompare(activity.app ?? "") == .orderedSame) {
                Text(activity.subject)
                    .font(Theme.codeFont)
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .lineLimit(expanded ? nil : 3)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let reason = activity.reason, !reason.isEmpty, activity.status == .waiting, activity.kind != .loginRequest, activity.remote == nil {
                Text(reason.sentenceStart)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
            }

            if activity.kind == .loginRequest || activity.remote != nil {
                // The form and a remote step carry their own buttons.
                EmptyView()
            } else if activity.status == .waiting, activity.kind == .handOver {
                HStack(spacing: 8) {
                    if let app = activity.app, let running = Self.running(app) {
                        Button("Open \(app)") { running.activate() }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                    Spacer()
                    Button("Not Now") { model.resolveApproval(message.id, approve: false) }
                        .buttonStyle(SecondaryButtonStyle())
                    Button("I’m done") { model.resolveApproval(message.id, approve: true) }
                        .buttonStyle(PrimaryButtonStyle())
                }
            } else if activity.status == .waiting {
                HStack(spacing: 8) {
                    Spacer()
                    Button("Deny") { model.resolveApproval(message.id, approve: false) }
                        .buttonStyle(SecondaryButtonStyle())
                        .help("Deny (⌥⌘⌫)")
                    Button(approvalActionLabel) {
                        model.resolveApproval(message.id, approve: true)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .help("\(approvalActionLabel) (⌥⌘↩)")
                }
            } else if let output = activity.output, !output.isEmpty {
                Button {
                    expanded.toggle()
                } label: {
                    Text(output)
                        .font(Theme.codeSmall)
                        .foregroundStyle(activity.status == .failed ? Theme.danger : Theme.secondary)
                        .lineLimit(expanded ? 40 : 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.quiet)
                .help(expanded ? "Show less" : "Show more")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: Theme.cardWidth, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: activity.status == .waiting ? Theme.askRadius : 14, style: .continuous)
                .strokeBorder(activity.status == .waiting ? Theme.tint(.amber).opacity(0.55) : Theme.hairlineStrong, lineWidth: 1)
        )
        .animation(Theme.settle, value: activity.status)
        .animation(Theme.settle, value: expanded)
    }

    /// A command or page read that is not asking anything: one line that opens on a click, so a
    /// run of them reads as a list rather than a stack of boxes. Jobs keep their card and Stop.
    static func runsInALine(_ activity: Activity) -> Bool {
        (activity.kind == .command || activity.kind == .web) && activity.jobID == nil
            && [.running, .done, .failed].contains(activity.status)
            // One nobody knows the end of keeps its card, with the way to ask.
            && (activity.remote == nil || activity.status == .done || activity.commandExitCode != nil)
    }

    /// The open app with this name, to bring forward for the person.
    private static func running(_ name: String) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first {
            $0.localizedName?.compare(name, options: .caseInsensitive) == .orderedSame
        }
    }

    private func reveal() {
        if let file = try? model.localWorkspace(for: agentID)?.resolve(activity.subject) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }
}

private struct StatusBadge: View {
    let status: Activity.Status
    /// The person's own turn reads as theirs: "Your turn", then "Not done" for a no.
    var handOver = false

    var body: some View {
        HStack(spacing: 5) {
            switch status {
            case .waiting:
                PulseDot(color: Theme.tint(.amber))
                Text(handOver ? "Your turn" : "Needs you")
            case .running:
                ProgressView().controlSize(.mini)
                Text("Running")
            case .done:
                Image(systemName: "checkmark").font(Theme.Glyph.check)
                Text("Done")
            case .denied:
                Text(handOver ? "Not done" : "Denied")
            case .failed:
                Text("Failed").foregroundStyle(Theme.danger)
            }
        }
        .font(Theme.caption)
        .foregroundStyle(Theme.tertiary)
    }
}

/// Outlined, for the safe choice next to a primary one.
struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SecondaryLabel(configuration: configuration)
    }

    /// A ring at rest, filled under the pointer.
    private struct SecondaryLabel: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(Theme.secondaryButton)
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(Theme.hover.shown(when: hovering && isEnabled), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairlineStrong, lineWidth: 1))
                .opacity(isEnabled ? 1 : 0.45)
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.96 : 1)
                .onHover { hovering = $0 }
                .animation(Theme.quick, value: hovering)
                .animation(Theme.quick, value: configuration.isPressed)
                .clickable(isEnabled)
        }
    }
}
