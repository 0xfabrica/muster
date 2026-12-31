import Foundation

/// Which tools a teammate has where it works (ADR 0075). Away from this Mac the list says what may
/// run and everything else is refused, so a tool added later stays out until someone decides.
enum DestinationPolicy {
    /// Tools a `WorkspaceExecutor` carries out in the workspace itself.
    static let remoteTools: Set<String> = [
        "list_files", "find_files", "read_file", "search_files", "read_git",
        "write_file", "edit_file", "run_command",
    ]

    /// What a server adds: a teammate's own jobs in its workspace (ADR 0078).
    static let serverTools: Set<String> = ["job_output", "job_kill", "job_list"]

    /// The ones that change nothing.
    static let remoteReads: Set<String> = ["list_files", "find_files", "read_file", "search_files", "read_git"]

    static func allows(_ tool: String, isConnector: Bool = false, on destination: Destination) -> Bool {
        switch destination {
        case .local: true
        case .remote: !isConnector && remoteTools.contains(tool)
        case .unreadable, .undecided: false
        }
    }

    static func refusal(_ tool: String) -> String {
        "Error: `\(tool)` is not available in a remote workspace, and nothing ran. Available tools: \(remoteTools.sorted().joined(separator: ", "))."
    }

    /// Only a brain Muster calls over its API: a coding tool on this Mac brings hands of its own.
    static func allows(brain providerID: UUID, on destination: Destination) -> Bool {
        destination.isLocal || LocalBrain(providerID: providerID) == nil
    }
}
