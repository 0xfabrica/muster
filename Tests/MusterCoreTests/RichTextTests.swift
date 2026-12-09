import Foundation
import MusterCore
import Testing

@Suite("Rich text")
struct RichTextTests {
    @Test func aReplyBecomesBlocks() {
        let reply = """
        ## Plan

        Two things are **stuck**:
        - Transportes Ruiz, card expired
        - Logística Sur,
          bank said no

        1. Email both
        2. Wait a day

        > Fleet has drafts ready.

        ```swift
        let total = 2_960 // euros
        ```

        | Villa | Price |
        |---|---:|
        | Olivar | 2,600 € |

        ---
        Done.
        """
        #expect(RichBlock.parse(reply) == [
            .heading(level: 2, text: "Plan"),
            .paragraph("Two things are **stuck**:"),
            .bullets(["Transportes Ruiz, card expired", "Logística Sur, bank said no"]),
            .numbered(start: 1, items: ["Email both", "Wait a day"]),
            .quote("Fleet has drafts ready."),
            .code(language: "swift", text: "let total = 2_960 // euros"),
            .table(header: ["Villa", "Price"], rows: [["Olivar", "2,600 €"]]),
            .rule,
            .paragraph("Done."),
        ])
    }

    @Test func anUnclosedFenceIsCodeStillStreaming() {
        #expect(RichBlock.parse("Here:\n```py\nprint(1)") == [
            .paragraph("Here:"),
            .code(language: "py", text: "print(1)"),
        ])
        #expect(RichBlock.parse("") == [])
        #expect(RichBlock.parse("#hashtag is text") == [.paragraph("#hashtag is text")])
    }

    @Test func codeIsColoredByToken() {
        let code = #"let name = "Muster" // hi"#
        let spans = CodeToken.spans(in: code, language: "swift")
        let words = spans.map { (String(code[$0.range]), $0.token) }
        #expect(words.map(\.0) == ["let", "\"Muster\"", "// hi"])
        #expect(words.map(\.1) == [.keyword, .string, .comment])

        let python = "def f(x):\n    return x * 2  # double"
        let tokens = CodeToken.spans(in: python, language: "python").map { String(python[$0.range]) }
        #expect(tokens == ["def", "return", "2", "# double"])
        #expect(CodeToken.spans(in: "SELECT id FROM users", language: "sql").count == 2)
    }

    @Test func taskListsAndPipelessTablesParseCleanly() {
        let reply = """
        - [x] Shipped Daytona UI
        - [ ] Polish snapshots

        Item | Cost
        ---|---:
        Linux | $0.14
        macOS | $137.80
        """
        #expect(RichBlock.parse(reply) == [
            .tasks([
                .init(done: true, text: "Shipped Daytona UI"),
                .init(done: false, text: "Polish snapshots"),
            ]),
            .table(header: ["Item", "Cost"], rows: [["Linux", "$0.14"], ["macOS", "$137.80"]]),
        ])
    }

    @Test func diffJsonAndMarkupTokensColorCleanly() {
        let diff = "@@ -1,2 +1,2 @@\n-old\n+new"
        #expect(CodeToken.spans(in: diff, language: "diff").map(\.token) == [.type, .removed, .added])

        let json = #"{"ok": true, "count": 3, "name": "Muster"}"#
        #expect(CodeToken.spans(in: json, language: "json").map(\.token) == [.type, .keyword, .type, .number, .type, .string])

        let html = #"<div class="card"><!-- note --></div>"#
        #expect(CodeToken.spans(in: html, language: "html").map(\.token) == [.keyword, .type, .string, .comment, .keyword])

        #expect(ModelName.display("") == "Default")
    }

    @Test func draftsOpenInMailWithEveryField() throws {
        let draft = Draft(to: ["ana@ruiz.es"], cc: ["ops@muster.app"], subject: "Card expired", body: "Hi Ana,\nnew card?")
        let url = try #require(draft.mailtoURL)
        #expect(url.absoluteString.hasPrefix("mailto:ana@ruiz.es?"))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "subject" }?.value == "Card expired")
        #expect(items.first { $0.name == "body" }?.value == "Hi Ana,\nnew card?")
        #expect(items.first { $0.name == "cc" }?.value == "ops@muster.app")
        #expect(Draft.addresses(" a@b.c; d@e.f ,") == ["a@b.c", "d@e.f"])
        #expect(draft.transcript.contains("an email to ana@ruiz.es (\"Card expired\")"))
    }

    @Test func previewsReadAsPlainText() {
        #expect(ChatMessage(role: .assistant, content: "## Week to **Friday**\nmore").preview == "Week to Friday")
        #expect(ChatMessage(role: .assistant, content: "```py\nx = 1\n```\n- done it").preview == "done it")
        #expect(ChatMessage(role: .assistant, content: "2. second").preview == "second")
        let card = ChatMessage(role: .assistant, content: "", draft: Draft(to: ["ana@ruiz.es"], body: "Hi"))
        #expect(card.preview == "Drafted an email to ana@ruiz.es")
    }
}

@MainActor
@Suite("Choice cards", .serialized)
struct ChoiceCardTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func aTeammateAsksWithOptionsAndThePicksComeBackAsTheAnswer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [.toolCall(ToolCall(id: "1", name: "ask_choices", arguments: #"{"question":"Which sections should the update cover?","options":["Revenue and burn","Key hires","Product launches","Asks for investors"],"multiple":true}"#))],
            [.text("Got this week's numbers. Which sections do you want?")],
            [.text("Drafting revenue and launches.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let lead = try #require(model.agents.first)

        model.send("draft the investor update", to: lead.id)
        await model.waitForReply(lead.id)

        let card = try #require(model.messages(for: lead.id).first { $0.choice != nil })
        #expect(card.choice?.options.count == 4)
        #expect(card.choice?.multiple == true)
        #expect(card.choice?.picked == nil)
        // The tool tells the model to wait for the answer instead of guessing.
        #expect(provider.received[1].turns.last?.content?.contains("wait") == true)

        model.answerChoice(card.id, of: lead.id, picks: [0, 2])
        await model.waitForReply(lead.id)

        #expect(model.messages(for: lead.id).first { $0.id == card.id }?.choice?.picked == [0, 2])
        let answer = try #require(provider.received.last?.turns.last?.content)
        #expect(answer == "Revenue and burn; Product launches")
        // A card answers once.
        model.answerChoice(card.id, of: lead.id, picks: [1])
        #expect(model.messages(for: lead.id).first { $0.id == card.id }?.choice?.picked == [0, 2])
        #expect(provider.received.count == 3)
    }
}

@Suite("Table export")
struct TableExportTests {
    @Test func markdownKeepsItsShapeAndEscapesPipes() {
        let text = TableExport.markdown(header: ["Product", "Next"], rows: [["Relay", "Tue | Wed"]])
        #expect(text == "| Product | Next |\n| --- | --- |\n| Relay | Tue \\| Wed |")
    }

    @Test func csvQuotesWhatNeedsQuotingAndDropsMarks() {
        let text = TableExport.csv(header: ["Name", "Note"], rows: [["**Relay**", "says \"hi\", twice"], ["Crew", "ok"]])
        #expect(text == "Name,Note\nRelay,\"says \"\"hi\"\", twice\"\nCrew,ok")
    }
}
