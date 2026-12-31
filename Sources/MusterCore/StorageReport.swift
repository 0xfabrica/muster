import Foundation

/// What Muster keeps on this Mac, measured on disk: each kind of thing by size and by teammate,
/// with the disk's free space. Measured when asked, off the main actor; never saved.
public struct StorageReport: Equatable, Sendable {
    public enum Part: String, CaseIterable, Identifiable, Sendable {
        case conversations, workspaces, outputs, restorePoints, backups, skills, tools, other

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .conversations: "Chats and settings"
            case .workspaces: "Teammates' folders"
            case .outputs: "Saved tool output"
            case .restorePoints: "Copies for Restore"
            case .backups: "Daily backups"
            case .skills: "Skills"
            case .tools: "Installed tools"
            case .other: "Other"
            }
        }

        public var detail: String {
            switch self {
            case .conversations: "Every chat, room and setting, in one file."
            case .workspaces: "What teammates without a project folder write, and the files you attach."
            case .outputs: "Long command and page output, kept for teammates to read back. Cleans itself after a week."
            case .restorePoints: "The earlier version of each file a teammate changed, for Restore."
            case .backups: "A copy of the chats and settings for each of the last 7 days."
            case .skills: "Skills you added to the library."
            case .tools: "Helpers Muster installed for you, like agent-desktop."
            case .other: "Your photo and anything else in Muster's folder."
            }
        }

        /// The folder under Muster's own, or nil for parts that are files.
        public var folderName: String? {
            switch self {
            case .workspaces: "Workspaces"
            case .outputs: "Spill"
            case .restorePoints: "Checkpoints"
            case .backups: "Backups"
            case .skills: "Skills"
            case .tools: "Tools"
            case .conversations, .other: nil
            }
        }

        /// What can go without losing anything the person made: output is read back once, copies
        /// only feed Restore, and the newest backup always stays.
        public var clearable: Bool { self == .outputs || self == .restorePoints || self == .backups }

        /// Parts kept in one folder per teammate.
        public var perTeammate: Bool { self == .workspaces || self == .outputs || self == .restorePoints }
    }

    public struct Line: Identifiable, Equatable, Sendable {
        public var part: Part
        public var bytes: Int64
        /// Of `bytes`, each teammate's share, for parts kept per teammate.
        public var byTeammate: [UUID: Int64]
        public var id: Part { part }
    }

    public var lines: [Line]
    /// Folders, output and copies of teammates no longer in the crew: deleting a teammate leaves
    /// its folder, in case something in it is wanted.
    public var leftBehind: Int64
    public var freeOnDisk: Int64?
    public var folder: URL

    public var total: Int64 { lines.reduce(0) { $0 + $1.bytes } }

    public func line(_ part: Part) -> Line? { lines.first { $0.part == part } }

    /// Every teammate's share across parts, chats included, largest first.
    public func byTeammate(chats: [UUID: Int64]) -> [(id: UUID, bytes: Int64)] {
        var sum = chats
        for line in lines { for (id, bytes) in line.byTeammate { sum[id, default: 0] += bytes } }
        return sum.map { ($0.key, $0.value) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
    }

    /// Measures Muster's folder (the one holding `state.json`). `teammates` are the ones still in
    /// the crew; folders named for anyone else count as left behind.
    public static func measure(folder: URL, stateFile: URL, teammates: Set<UUID>) -> StorageReport {
        let manager = FileManager.default
        var lines: [Line] = []
        var leftBehind: Int64 = 0
        var counted: Set<String> = [stateFile.lastPathComponent]
        for part in Part.allCases {
            guard let name = part.folderName else { continue }
            counted.insert(name)
            let url = folder.appendingPathComponent(name, isDirectory: true)
            var line = Line(part: part, bytes: size(of: url), byTeammate: [:])
            if part.perTeammate {
                for child in (try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] {
                    guard let id = UUID(uuidString: child.lastPathComponent) else { continue }
                    let bytes = size(of: child)
                    if teammates.contains(id) { line.byTeammate[id] = bytes } else { leftBehind += bytes }
                }
            }
            lines.append(line)
        }
        let rest = ((try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { !counted.contains($0.lastPathComponent) }
        lines.insert(Line(part: .conversations, bytes: size(of: stateFile), byTeammate: [:]), at: 0)
        lines.append(Line(part: .other, bytes: rest.reduce(0) { $0 + size(of: $1) }, byTeammate: [:]))
        #if os(macOS)
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        #else
        let free = (try? manager.attributesOfFileSystem(forPath: folder.path))?[.systemFreeSize] as? Int64
        #endif
        return StorageReport(lines: lines, leftBehind: leftBehind, freeOnDisk: free, folder: folder)
    }

    /// A file's size on disk, or everything under a folder.
    static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        if let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true {
            return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walker {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }
}
