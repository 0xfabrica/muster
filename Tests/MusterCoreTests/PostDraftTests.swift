import Foundation
@testable import MusterCore
import Testing

@Suite("Social drafts")
struct PostDraftTests {
    @Test func linksOnlyOpenOriginalPosts() throws {
        let post = try #require(Draft.XPost(url: "https://twitter.com/demo_1/status/12345?tracking=removed", excerpt: "Example"))
        #expect(post.link?.absoluteString == "https://x.com/demo_1/status/12345")
        for raw in ["file:///tmp/file", "https://x.com.bad.example/me/status/23", "https://x.com/a/status/hi",
                    "https://me@x.com/a/status/5", "https://x.com/a%2Fb/status/5", "https://x.com/a/status/0"] {
            #expect(Draft.XPost(url: raw) == nil)
        }
    }

    @MainActor
    @Test func deliveredDraftsStayLocalAndPageAsOneRow() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel.offline(store: StateStore(fileURL: folder.appendingPathComponent("state.json")), secrets: MemorySecrets.keyed)
        let agent = try #require(model.agents.first)
        let invalid = ToolCall(id: "bad", name: "draft_message", arguments: #"{"body":"No","reply_to_url":"https://example.org/a"}"#)
        #expect(model.useDraft(invalid, as: agent).hasPrefix("Error:"))
        for index in 1...3 {
            _ = model.useDraft(ToolCall(id: "d", name: "draft_message",
                arguments: #"{"body":"Reply","reply_to_url":"https://x.com/sample/status/\#(index)","source_excerpt":"A question"}"#), as: agent)
        }
        let posts = model.messages(for: agent.id).filter { $0.draft != nil }
        #expect(posts.count == 3)
        #expect(posts.allSatisfy { $0.draft?.status == .ready })
        let first = try #require(posts.first)
        let last = try #require(posts.last)
        let page = TimelineRow.page(posts, limit: 1)
        guard case let .postDrafts(group) = page.rows.first else { Issue.record("Missing draft group"); return }
        #expect(group == posts)
        #expect(page.total == 1)
        #expect(page.rows.first?.id == first.id)
        #expect(page.rows.first?.contains(last.id) == true)
        #expect(first.draft?.transcript.contains("/status/1") == true)
        let interrupt = ChatMessage(role: .user, content: "Another topic")
        #expect(TimelineRow.rows([first, interrupt, last]).count == 3)
    }

    @Test func socialWriterTemplateIsInCatalog() throws {
        let template = try #require(TeammateCatalog.templates.first { $0.id == "social-writer" })
        #expect(template.name == "Social Writer")
        #expect(template.instructions.contains("draft_message"))
        #expect(template.instructions.contains("reply_to_url"))
    }
}
