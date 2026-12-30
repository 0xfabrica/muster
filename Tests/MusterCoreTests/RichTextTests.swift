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

    @Test func standaloneImageAndVideoLinesParseAsMediaBlocks() {
        let reply = """
        Ready for review:

        ![Hero keyframe](https://cdn.picsart.com/hero.png)

        [Launch Reel 9:16](https://cdn.higgsfield.ai/reel.mp4)

        https://cdn.fal.media/clip.mov

        Watch inline [clip](https://cdn.fal.media/clip.mp4) in text.
        """
        #expect(RichBlock.parse(reply) == [
            .paragraph("Ready for review:"),
            .media(kind: .image, alt: "Hero keyframe", url: "https://cdn.picsart.com/hero.png"),
            .media(kind: .video, alt: "Launch Reel 9:16", url: "https://cdn.higgsfield.ai/reel.mp4"),
            .media(kind: .video, alt: "clip.mov", url: "https://cdn.fal.media/clip.mov"),
            .paragraph("Watch inline [clip](https://cdn.fal.media/clip.mp4) in text."),
        ])
    }

    @Test func previewCardsRequireMediaFilesOrUncredentialedWebLinks() {
        for raw in ["file:///tmp/Example.app", "file://server/share/photo.png", "https://user:pass@example.org/file.mp4", "https:video.mp4"] {
            let line = "![Preview](\(raw))"
            #expect(RichBlock.parse(line) == [.paragraph(line)])
        }
        #expect(RichBlock.parse("![Local](file:///tmp/a.png)") == [.media(kind: .image, alt: "Local", url: "file:///tmp/a.png")])
    }

    @Test func zeroAllocationLineCountFirstLinesAndDiffStatsAreExact() {
        let multi = "a\nb\nc\nd"
        #expect(RichBlock.lineCount(of: multi) == 4)
        #expect(RichBlock.lineCount(of: "single") == 1)
        #expect(RichBlock.firstLines(of: multi, limit: 2) == "a\nb")
        #expect(RichBlock.firstLines(of: multi, limit: 10) == multi)

        let diff = """
        --- a/App.swift
        +++ b/App.swift
        @@ -1,3 +1,4 @@
         let a = 1
        -let b = 2
        +let b = 3
        +let c = 4
        """
        let stats = RichBlock.diffStats(in: diff)
        #expect(stats.added == 2)
        #expect(stats.removed == 1)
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

@Test func tableOrderCyclesThroughStableNumericSortAndOriginalRows() {
    var order = TableOrder()
    let rows = [["A", "€1.200,50"], ["B", "-2,5"], [], ["C", "€1,200.50"], ["D", "9"]]
    order.cycle(1)
    #expect(order.indices(rows) == [1, 4, 0, 3, 2])
    order.cycle(1)
    #expect(order.indices(rows) == [0, 3, 4, 1, 2])
    order.cycle(1)
    #expect(order.indices(rows) == Array(rows.indices))
    order.cycle(0)
    #expect(order.indices(rows) == [0, 1, 3, 4, 2])
}

@Suite("Tables read as tables")
struct TableReadingTests {
    @Test func searchNeedsEveryWordInAnyCell() {
        let rows = [["Okta", "Mira Sol"], ["Nóminas", "Ada Lin"], ["Slack", "Ada Lin"]]
        #expect(TableSearch.indices(rows, matching: "ada nominas") == [1])
        #expect(TableSearch.indices(rows, matching: " ") == [0, 1, 2])
        #expect(TableSearch.indices(rows, matching: "zoom").isEmpty)
    }

    @Test func aColumnOfStatesIsToldFromProse() {
        #expect(TableStatus.isColumn(["Needs review", "Approved", "Revoke"]))
        #expect(TableStatus.isColumn(["✅ Hecho", "Pendiente", "", "En revisión"]))
        #expect(!TableStatus.isColumn(["Reword", "Keep", "Reword"]))
        #expect(!TableStatus.isColumn(["Approved", "The document says it was approved last week"]))
        #expect(TableStatus.of("Failed") == .bad && TableStatus.of("Owner") == .neutral)
    }
}

@Suite("Table columns")
struct TableColumnsTests {
    @Test func shortColumnsKeepTheirTextAndLongOnesShareTheRest() {
        let widths = TableColumns.widths(ideal: [430, 60, 900], available: 560, floor: 110)
        #expect(widths == [250, 60, 250])
    }

    @Test func aTableThatFitsFillsTheWidth() {
        #expect(TableColumns.widths(ideal: [100, 50], available: 250, floor: 110) == [150, 100])
    }

    @Test func tooManyColumnsStopAtTheNarrowest() {
        #expect(TableColumns.widths(ideal: [300, 40, 300], available: 200, floor: 110) == [110, 40, 110])
        #expect(TableColumns.widths(ideal: [], available: 200, floor: 110).isEmpty)
    }

    @Test func noLongColumnFallsUnderTheFloorWhileTheTableFits() {
        let widths = TableColumns.widths(ideal: [111, 112, 700, 20], available: 351, floor: 110)
        #expect(widths.reduce(0, +) == 351)
        #expect(widths.prefix(3).allSatisfy { $0 >= 110 })
    }
}

@Suite("Connector results")
struct ToolResultTests {
    @Test func aListReadsAsCountAndNames() {
        let result = ToolResult(#"{"total_count":5,"items":[{"number":228,"title":"CI: \"green\"","state":"CLOSED","labels":[{"name":"x"}]}]}"#)
        #expect(result.count == "5 results")
        #expect(result.rows.map(\.title) == ["#228 CI: \"green\""])
        #expect(result.rows.first?.detail == "closed")
        #expect(ToolResult("[]").count == "No results")
        #expect(ToolResult(#"[{"name":"a"},{"name":"b"}]"#).count == "2 results")
    }

    @Test func aResultCutHalfwayKeepsWhatArrivedWhole() {
        let result = ToolResult(#"{"issues":[{"number":1,"title":"One"},{"number":2,"title":"Tw … (cut) … "}]}"#.replacingOccurrences(of: #" "}]}"#, with: ""))
        #expect(result.count == nil)
        #expect(result.rows.map(\.title) == ["#1 One"])
        #expect(result.laidOut.hasPrefix("{\n  \"issues\": [\n    {\n      \"number\": 1,"))
    }

    @Test func plainTextIsLeftAlone() {
        let result = ToolResult("One page: {draft}")
        #expect(!result.isJSON && result.count == nil && result.laidOut == "One page: {draft}")
    }

    @Test func aPatternReadsAsItsTerms() {
        #expect(Activity.searchTerms(#"slice\(|Cargar|LoadMore"#) == ["slice(", "Cargar", "LoadMore"])
        #expect(Activity.searchTerms("(a|b)c") == ["(a|b)c"])
        #expect(Activity.searchTerms("Lucía") == ["Lucía"])
        #expect(Activity(kind: .connector, subject: "search_pull_requests").toolLabel == "Search pull requests")
    }

    @Test func connectorCallsFoldUnlessTheyWaitOrFail() {
        func folds(_ status: Activity.Status) -> Bool { Activity(kind: .connector, subject: "x", status: status).folds }
        #expect(folds(.done) && folds(.running))
        #expect(!folds(.waiting) && !folds(.failed) && !folds(.denied))
        // A new routine is news, so it stays in view.
        #expect(!Activity(kind: .schedule, subject: "Weekly memo", status: .done).folds)
    }

    @Test func aFailedCallFoldsOnlyOnceItsRetryWorked() {
        func call(_ tool: String, _ status: Activity.Status) -> ChatMessage {
            ChatMessage(role: .assistant, content: "", activity: Activity(kind: .connector, subject: tool, status: status, app: "GitHub"))
        }
        let retried = [call("list", .failed), call("list", .done), call("read", .done)]
        #expect(TimelineRow.rows(retried).count == 1)
        // Another tool working, or a retry after the person wrote again, does not make up for it.
        #expect(TimelineRow.rows([call("list", .failed), call("read", .done)]).count == 2)
        let later = [call("list", .failed), ChatMessage(role: .user, content: "again"), call("list", .done)]
        #expect(TimelineRow.rows(later).count == 3)
    }
}

@Suite("Dot dither")
struct DotDitherTests {
    @Test func brighterMeansMoreDotsAndEveryThresholdIsUsedOnce() {
        #expect(Set(DotDither.order).count == 64)
        func dots(_ strength: Double) -> Int {
            // A reach far past the field: the level is close to even across it.
            DotDither.cells(DotLight(x: 0.5, y: 0.5, reach: 50, strength: strength), columns: 64, rows: 64).count { $0 > 0 }
        }
        #expect(dots(0) == 0)
        #expect(dots(0.25) < dots(0.5) && dots(0.5) < dots(1))
        #expect(abs(dots(0.5) - 2_048) < 80)
    }

    @Test func theLoopClosesAndAStillLightIgnoresTime() {
        let moving = DotLight(x: 0.5, y: 0.3, ripple: 1)
        let start = DotDither.cells(moving, columns: 40, rows: 60, phase: 0)
        #expect(DotDither.cells(moving, columns: 40, rows: 60, phase: 0.4) != start)
        let still = DotLight(x: 1, y: 0)
        #expect(DotDither.cells(still, columns: 40, rows: 60, phase: 0) == DotDither.cells(still, columns: 40, rows: 60, phase: 0.4))
        #expect(abs(moving.level(atX: 0.4, y: 0.4, aspect: 1, phase: 0) - moving.level(atX: 0.4, y: 0.4, aspect: 1, phase: 1)) < 1e-9)
        #expect(DotDither.cells(still, columns: 0, rows: 5).isEmpty)
    }
}
