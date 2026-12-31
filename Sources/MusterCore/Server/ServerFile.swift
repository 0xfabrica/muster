import Foundation
#if os(macOS)
import CryptoKit
#endif

/// The server's state on disk: opening it only when it makes sense, copying it out, and putting a copy back
/// (ADR 0078).
struct ServerFile {
    let folder: URL
    var store: StateStore

    init(folder: String) {
        self.folder = URL(fileURLWithPath: folder, isDirectory: true)
        store = StateStore(fileURL: self.folder.appendingPathComponent("state.json"))
        store.isDurable = true
    }

    var lockFile: URL { folder.appendingPathComponent("server.lock") }

    private struct Stamp: Decodable {
        struct Server: Decodable { let schema: Int }
        let server: Server?
    }

    /// What is there, or nil when nothing is yet. It never opens a copy by itself: an older one may ask for
    /// something that was already done, so putting it back is the owner's to say.
    func open() throws -> AppState? {
        guard FileManager.default.fileExists(atPath: store.fileURL.path) else { return nil }
        let data = try Data(contentsOf: store.fileURL)
        try Self.check(data)
        do {
            return try store.load()
        } catch {
            throw ServerProblem("state.json cannot be read. Nothing was changed. Restore a copy from Backups, or one you made.")
        }
    }

    /// A state this server can open: its own kind, and not from a newer one.
    private static func check(_ data: Data) throws {
        guard let stamp = try? JSONDecoder().decode(Stamp.self, from: data) else { throw ServerProblem("state.json cannot be read. Nothing was changed.") }
        guard let schema = stamp.server?.schema else { throw ServerProblem("That is a Mac's state, not a server's. A server never takes one.") }
        guard schema <= ServerRecord.currentSchema else {
            throw ServerProblem("The data is from a newer Muster Server (schema \(schema), and this one knows \(ServerRecord.currentSchema)). Run that version, or restore a copy from before.")
        }
    }

    // MARK: Copies

    /// A copy in one file: the state, when it was made and a sum to tell whether it is whole. It holds every
    /// conversation, and no secret.
    struct Copy: Codable {
        static let kind = "muster-server-copy"
        var kind = Copy.kind
        var madeAt: Date
        var sha256: String
        var state: Data
    }

    static func sum(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Never over a file that is there.
    static func copy(_ state: AppState, to file: String, at date: Date) throws {
        guard file.hasPrefix("/") else { throw ServerProblem("Say the whole path of the copy.") }
        guard !FileManager.default.fileExists(atPath: file) else { throw ServerProblem("There is already something at \(file).") }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(state)
        try DurableFile.write(encoder.encode(Copy(madeAt: date, sha256: sum(data), state: data)), to: URL(fileURLWithPath: file))
    }

    /// Puts a copy in place of what is there, which is kept beside it. Everything it had going is ended, and
    /// nothing starts until the owner says so: the server it was copied from may have gone on.
    func restore(_ file: String, at date: Date) throws -> URL? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)) else { throw ServerProblem("Cannot read \(file).") }
        guard let copy = try? decoder.decode(Copy.self, from: data), copy.kind == Copy.kind else { throw ServerProblem("\(file) is not a copy of a Muster Server.") }
        guard Self.sum(copy.state) == copy.sha256 else { throw ServerProblem("\(file) is damaged, so nothing was changed.") }
        try Self.check(copy.state)
        guard let state = try? decoder.decode(AppState.self, from: copy.state) else { throw ServerProblem("\(file) cannot be read, so nothing was changed.") }
        var kept: URL?
        if FileManager.default.fileExists(atPath: store.fileURL.path) {
            let aside = folder.appendingPathComponent("state-before-restore-\(Int(date.timeIntervalSince1970)).json")
            guard !FileManager.default.fileExists(atPath: aside.path) else { throw ServerProblem("A restore was made this very second. Try again.") }
            // A second name first: at no moment is there no state.
            try FileManager.default.copyItem(at: store.fileURL, to: aside)
            kept = aside
        }
        try store.save(Self.held(state, at: date))
        return kept
    }

    /// A copied state with nothing left that could happen a second time.
    static func held(_ copy: AppState, at date: Date) -> AppState {
        var state = copy
        state.fillSentSteps(at: date)
        var server = state.server ?? ServerRecord()
        let old = server.id
        server.id = UUID()
        server.isHeld = true
        for index in server.runs.indices where server.runs[index].status == .open {
            server.runs[index].status = .stopped
            server.runs[index].endedAt = date
            server.runs[index].note = "It was going on when the copy was made."
        }
        for index in server.jobs.indices where server.jobs[index].isGoing {
            server.jobs[index].status = .lost
            server.jobs[index].endedAt = date
        }
        // How they ended is not known here, and may never be. Their teammates wait for their owner.
        if server.blocks == nil { server.blocks = [:] }
        for step in server.steps ?? [] where !step.isAcknowledged && server.blocks?[step.agentID] == nil {
            server.blocks?[step.agentID] = TeammateBlock(
                why: "This is from a copy, made before anyone knew how a step ended. Look at how things are in its workspace, then write to it or say `unblock`.",
                at: date, runID: nil
            )
        }
        server.steps = server.steps?.filter { !$0.isAcknowledged }.map { var step = $0; step.fate = .unknown; return step }
        // It is another server now: a client that followed the old one has to read everything again.
        server.journal = Journal()
        server.journal.record(.server, status: "restored", at: date)
        state.server = server
        for index in state.routines.indices where state.routines[index].owner == old {
            state.routines[index].owner = server.id
            state.routines[index].enabled = false
        }
        state.pendingApprovals = []
        for index in state.conversations.indices {
            for row in state.conversations[index].messages.indices {
                guard let activity = state.conversations[index].messages[row].activity else { continue }
                if [.waiting, .running].contains(activity.status) {
                    state.conversations[index].messages[row].activity?.status = .failed
                    state.conversations[index].messages[row].activity?.output = activity.remote?.fate == .sent
                        ? "This is from a copy, made before anyone knew how it ended. It may have run."
                        : "This is from a copy, and was not answered in it. It did not run here."
                }
                if activity.remote?.fate == .sent { state.conversations[index].messages[row].activity?.remote?.fate = .unknown }
            }
        }
        return state
    }
}
