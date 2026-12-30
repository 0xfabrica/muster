import Foundation
import Testing

/// Deleting a teammate, a chat or a key took one click and could not be undone. `Removal` asks
/// first; this keeps the calls that delete for good out of every other view.
@Test func nothingIsDeletedWithoutAsking() throws {
    let views = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/MusterUI")
    let deletes = try Regex(#"\.(deleteAgent|deleteRoom|clearConversation|clearRoom|deleteConnector|deleteRoutine|deleteMailAccount|removeGoogleAccount|deleteLogin|deleteCard|deleteAddress|removeSkill|disconnectTelegram|disconnectSlack)\("#)
    let files = try #require(FileManager.default.enumerator(at: views, includingPropertiesForKeys: nil))
    var asked = 0
    var found: [String] = []
    for case let file as URL in files where file.pathExtension == "swift" {
        let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
        for (index, line) in lines.enumerated() where line.contains(deletes) {
            if file.lastPathComponent == "Removal.swift" { asked += 1 } else { found.append("\(file.lastPathComponent):\(index + 1)") }
        }
    }
    #expect(asked == 14)
    #expect(found.isEmpty, "Go through Removal, which asks first")
}
