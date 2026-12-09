import AppKit
import MusterCore
import SwiftUI

/// What Muster keeps on this Mac: each kind of thing by size and by teammate, the disk's free
/// space, and Clear for what can go.
struct StorageSettings: View {
    @Environment(AppModel.self) private var model
    @State private var report: StorageReport?
    @State private var chats: [UUID: Int64] = [:]
    @State private var clearing: StorageReport.Part?
    @State private var clearingLeftBehind = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    Text("Everything Muster keeps on this Mac, in its own folder.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                    Spacer()
                    if let report {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([report.folder]) }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                }
                if let report {
                    content(report)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                }
            }
            .padding(20)
        }
        .task { await measure() }
        .confirmationDialog(
            clearing.map { "Clear \($0.title.lowercased())?" } ?? "",
            isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
            presenting: clearing
        ) { part in
            Button("Clear", role: .destructive) {
                model.clearStorage(part)
                Task { await measure() }
            }
        } message: { part in
            Text(Self.consequence(of: part))
        }
        .confirmationDialog(
            "Clear what removed teammates left?",
            isPresented: $clearingLeftBehind
        ) {
            Button("Clear", role: .destructive) {
                model.clearLeftBehind()
                Task { await measure() }
            }
        } message: {
            Text("Their folders, saved output and copies for Restore are deleted, not moved to the Bin.")
        }
    }

    private func measure() async {
        chats = model.chatBytes()
        let measured = await model.measureStorage()
        withAnimation(Theme.settle) { report = measured }
    }

    @ViewBuilder
    private func content(_ report: StorageReport) -> some View {
        let largest = report.lines.max { $0.bytes < $1.bytes }
        HStack(spacing: 10) {
            StatTile(title: "Muster uses", value: Self.bytes(report.total), detail: "in Application Support")
            StatTile(title: "Free on this Mac", value: report.freeOnDisk.map(Self.bytes) ?? "–", detail: "for apps and files")
            StatTile(title: "Largest", value: largest.map { Self.bytes($0.bytes) } ?? "–", detail: largest?.part.title ?? "")
        }

        SettingsLabeledGroup("What it keeps") {
            PartsBar(report: report)
                .padding(16)
            ForEach(report.lines.filter { $0.bytes > 0 || $0.part.clearable }) { line in
                SettingsHairline()
                PartRow(line: line) { clearing = line.part }
            }
        }

        let teammates = report.byTeammate(chats: chats).compactMap { row in
            model.agent(row.id).map { (row: row, agent: $0) }
        }
        if !teammates.isEmpty {
            SettingsLabeledGroup("By teammate", detail: "Its chat, its folder, its saved output and its copies for Restore.") {
                let top = max(teammates.first?.row.bytes ?? 1, 1)
                ForEach(Array(teammates.enumerated()), id: \.element.row.id) { index, item in
                    if index > 0 { SettingsHairline() }
                    TeammateRow(agent: item.agent, bytes: item.row.bytes, top: top, report: report, chat: chats[item.row.id] ?? 0)
                }
            }
        }

        if report.leftBehind > 0 {
            SettingsGroup {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Left by removed teammates")
                            .font(Theme.settingTitle)
                            .foregroundStyle(Theme.text)
                        Text("Deleting a teammate keeps its folder, in case something in it is wanted.")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                    }
                    Spacer(minLength: 8)
                    Text(Self.bytes(report.leftBehind))
                        .font(Theme.settingTitle).monospacedDigit().foregroundStyle(Theme.secondary)
                    Button("Clear…") { clearingLeftBehind = true }
                        .buttonStyle(SecondaryButtonStyle())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }

        Text("A project folder a teammate works in is yours, not Muster's, and is not counted here.")
            .font(Theme.rowDetail)
            .foregroundStyle(Theme.tertiary)
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func consequence(of part: StorageReport.Part) -> String {
        switch part {
        case .outputs: "Teammates can no longer read back long output they saved. A teammate at work keeps its own until it is done."
        case .restorePoints: "Restore and Undo disappear from every write and edit made so far. The files stay as they are now."
        case .backups: "Every daily copy but the newest is deleted."
        default: ""
        }
    }

    static func tint(_ part: StorageReport.Part) -> Color {
        switch part {
        case .conversations: Theme.tint(.sage)
        case .workspaces: Theme.tint(.sky)
        case .outputs: Theme.tint(.amber)
        case .restorePoints: Theme.tint(.iris)
        case .backups: Theme.tint(.coral)
        case .skills: Theme.tint(.rose)
        case .tools, .other: Theme.tertiary
        }
    }
}

/// The whole folder as one bar, a segment per part.
private struct PartsBar: View {
    let report: StorageReport

    var body: some View {
        let shown = report.lines.filter { $0.bytes > 0 }
        let total = max(report.total, 1)
        GeometryReader { proxy in
            HStack(spacing: 2) {
                ForEach(shown) { line in
                    Rectangle().fill(StorageSettings.tint(line.part))
                        .frame(width: max(3, (proxy.size.width - CGFloat(2 * max(shown.count - 1, 0))) * CGFloat(line.bytes) / CGFloat(total)))
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 10)
    }
}

private struct PartRow: View {
    let line: StorageReport.Line
    let clear: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(StorageSettings.tint(line.part)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 3) {
                Text(line.part.title)
                    .font(Theme.settingTitle)
                    .foregroundStyle(Theme.text)
                Text(line.part.detail)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text(StorageSettings.bytes(line.bytes))
                .font(Theme.settingTitle)
                .monospacedDigit()
                .foregroundStyle(Theme.secondary)
            if line.part.clearable {
                Button("Clear…", action: clear)
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(line.bytes == 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct TeammateRow: View {
    let agent: Agent
    let bytes: Int64
    let top: Int64
    let report: StorageReport
    let chat: Int64

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                AgentAvatar(agent: agent, size: 20)
                Text(agent.name).font(Theme.rowTitle).foregroundStyle(Theme.text).lineLimit(1)
            }
            .frame(width: 180, alignment: .leading)
            GeometryReader { proxy in
                Capsule().fill(Theme.tint(agent.tint).opacity(0.75))
                    .frame(width: max(4, proxy.size.width * CGFloat(bytes) / CGFloat(top)), height: 6)
                    .frame(maxHeight: .infinity)
            }
            .frame(height: 14)
            VStack(alignment: .trailing, spacing: 1) {
                Text(StorageSettings.bytes(bytes)).font(Theme.rowTitle).monospacedDigit().foregroundStyle(Theme.text)
                Text(detail).font(Theme.meta).foregroundStyle(Theme.tertiary).lineLimit(1)
            }
            .frame(width: 150, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    /// The part that weighs most, so the row says why it is large.
    private var detail: String {
        var parts: [(String, Int64)] = [("chat", chat)]
        for line in report.lines where line.part.perTeammate {
            let name = switch line.part {
            case .workspaces: "folder"
            case .outputs: "output"
            default: "copies"
            }
            parts.append((name, line.byTeammate[agent.id] ?? 0))
        }
        guard let most = parts.max(by: { $0.1 < $1.1 }), most.1 > 0 else { return "" }
        return "mostly its \(most.0)"
    }
}
