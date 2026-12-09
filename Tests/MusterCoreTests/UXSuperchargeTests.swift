import Foundation
import MusterCore
import Testing

@Suite("Command Palette search")
struct CommandSearchTests {
    @Test func exactPrefixSubstringAndFuzzyRanking() {
        let exact = CommandSearch.score(query: "fleet", title: "Fleet")
        let prefix = CommandSearch.score(query: "fl", title: "Fleet")
        let substring = CommandSearch.score(query: "eet", title: "Fleet")
        let fuzzy = CommandSearch.score(query: "cr", title: "Code Review")
        let miss = CommandSearch.score(query: "xyz", title: "Fleet")

        #expect(exact != nil && prefix != nil && substring != nil && fuzzy != nil)
        #expect(exact! > prefix!)
        #expect(prefix! > substring!)
        #expect(miss == nil)
    }

    @Test func multiWordAndDiacriticInsensitiveSearch() {
        let multi = CommandSearch.score(
            query: "daytona linux",
            title: "Settings · Cloud computers",
            subtitle: "Daytona API key, Linux & macOS sandboxes"
        )
        let diacritic = CommandSearch.score(query: "logistica", title: "Logística Sur")
        let noMatch = CommandSearch.score(query: "daytona stripe", title: "Settings · Cloud computers", subtitle: "Daytona")
        // Subsequence fuzzy matches only apply to titles, never noisy scattered letters in subtitles.
        let noNoisySubtitle = CommandSearch.score(query: "rev", title: "Settings · General", subtitle: "Appearance, voice, menu bar icon and notch")

        #expect(multi != nil)
        #expect(diacritic != nil)
        #expect(noMatch == nil)
        #expect(noNoisySubtitle == nil)
    }
}

@MainActor
@Suite("Attention strip", .serialized)
struct AttentionItemsTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func surfacesApprovalsHeldHandoffsOutcomesAndChoicesInPriorityOrder() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.demo()
        let lead = state.agents[0]
        let rentals = state.agents[1]
        let fleet = state.agents[2]
        let now = Date()

        // 1. Lead has a needs-decision handoff outcome in its trailing turn.
        state.updateConversation(for: lead.id) { convo in
            convo.messages = [
                ChatMessage(role: .user, content: "check invoices", createdAt: now.addingTimeInterval(-60)),
                ChatMessage(role: .assistant, content: "", createdAt: now.addingTimeInterval(-30), handoff: Handoff(
                    teammateID: fleet.id, request: "Invoices?", reply: "1 bouncing.",
                    outcome: HandoffOutcome(.needsDecision, detail: "Send reminder now?")
                )),
            ]
        }
        // 2. Fleet hit its step limit and waits on Continue.
        state.updateConversation(for: fleet.id) { convo in
            var stopped = ChatMessage(role: .assistant, content: "I reached this turn's step limit.", createdAt: now.addingTimeInterval(-10))
            stopped.choice = Choice(question: "Continue where I left off?", options: ["Continue"])
            convo.messages = [
                ChatMessage(role: .user, content: "audit repo", createdAt: now.addingTimeInterval(-40)),
                stopped,
            ]
        }
        // Rentals will trigger a live approval card via run_command.
        state.updateConversation(for: rentals.id) { $0.messages = [] }
        try store.save(state)
        let approvalProvider = ScriptedProvider([
            [call("run_command", #"{"command":"echo hi","reason":"check"}"#)],
            [.text("Done.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            config.name == "xAI" ? approvalProvider : ScriptedProvider(text: "ok")
        }
        model.send("run echo", to: rentals.id)
        await eventually { model.isWaitingForApproval(rentals.id) }

        let items = model.attentionItems
        #expect(model.hasAttentionItems)
        #expect(items.first?.kind == .approval)
        #expect(items.first?.agentID == rentals.id)
        #expect(items.contains { $0.kind == .needsDecision && $0.agentID == lead.id && $0.detail == "Send reminder now?" })
        #expect(items.contains { $0.kind == .stepLimit && $0.agentID == fleet.id })
        // Demo Inbox also has an open choice card in its trailing turn.
        #expect(items.contains { $0.kind == .choice })

        // Resolving the approval clears it from attentionItems.
        let cardID = try #require(items.first?.id)
        model.resolveApproval(cardID, approve: false)
        await model.waitForReply(rentals.id)
        #expect(!model.attentionItems.contains { $0.id == cardID })
    }

    @Test func personReplyingClearsTrailingOutcomesAndChoices() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.initial()
        let lead = state.agents[0]
        state.updateConversation(for: lead.id) { convo in
            convo.messages = [
                ChatMessage(role: .user, content: "check"),
                ChatMessage(role: .assistant, content: "", choice: Choice(question: "Pick one", options: ["A", "B"])),
            ]
        }
        try store.save(state)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in ScriptedProvider(text: "Got it.") }
        #expect(model.attentionItems.count == 1)

        model.send("Go with A", to: lead.id)
        await model.waitForReply(lead.id)
        #expect(model.attentionItems.isEmpty)
        #expect(!model.hasAttentionItems)
    }
}

@MainActor
@Suite("GitHub PR reviews in Code Rooms", .serialized)
struct GitHubPRTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func parsesURLsSlugsAndRemotes() {
        let fromURL = GitHubPR.firstReference(in: "Please review https://github.com/0xfabrica/muster/pull/42/files#diff-1 thanks")
        #expect(fromURL == GitHubPR.Reference(owner: "0xfabrica", repo: "muster", number: 42))

        let fromSlug = GitHubPR.parse("0xfabrica/muster#7")
        #expect(fromSlug == GitHubPR.Reference(owner: "0xfabrica", repo: "muster", number: 7))

        let fromNumber = GitHubPR.parse("#19", defaultRepo: (owner: "0xfabrica", repo: "muster"))
        #expect(fromNumber == GitHubPR.Reference(owner: "0xfabrica", repo: "muster", number: 19))

        let ssh = GitHubPR.parseGitHubRemote("git@github.com:0xfabrica/muster.git")
        #expect(ssh?.owner == "0xfabrica" && ssh?.repo == "muster")

        let https = GitHubPR.parseGitHubRemote("https://github.com/0xfabrica/muster")
        #expect(https?.owner == "0xfabrica" && https?.repo == "muster")
    }

    @Test func pastingPRURLIntoRoomLoadsDiffAndRunsAllMembersInParallel() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let seenLead = Locked<[String]>([])
        let seenFleet = Locked<[String]>([])
        let leadProvider = ScriptedProvider([[.text("Lead: looks clean.")]])
        let fleetProvider = ScriptedProvider([[.text("Fleet: check nil guard on line 14.")]])

        let fetchedRefs = Locked<[GitHubPR.Reference]>([])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { config, _ in
                if config.name == "Anthropic" { return leadProvider }
                if config.name == "OpenAI" { return fleetProvider }
                return ScriptedProvider(text: "ok")
            },
            fetchGitHubPR: { ref in
                fetchedRefs.value.append(ref)
                return GitHubPR.Summary(
                    reference: ref,
                    title: "Fix retry backoff",
                    author: "marta",
                    baseRef: "main",
                    headRef: "fix/retry",
                    additions: 12,
                    deletions: 3,
                    changedFiles: 1,
                    body: "Adds jitter to retries.",
                    diff: "diff --git a/Retry.swift b/Retry.swift\n+let maxRetries = 3"
                )
            }
        )
        let lead = try #require(model.agents.first { $0.name == "Lead" })
        let fleet = try #require(model.agents.first { $0.name == "Fleet" })
        let room = model.addRoom(name: "PR Review", memberIDs: [lead.id, fleet.id])

        model.post("Review https://github.com/0xfabrica/muster/pull/6", to: room.id)
        await model.waitForRoom(room.id)

        #expect(fetchedRefs.value == [GitHubPR.Reference(owner: "0xfabrica", repo: "muster", number: 6)])
        let leadPrompt = leadProvider.received.first?.turns.last?.content ?? ""
        let fleetPrompt = fleetProvider.received.first?.turns.last?.content ?? ""
        seenLead.value.append(leadPrompt)
        seenFleet.value.append(fleetPrompt)

        #expect(leadPrompt.contains("[GitHub PR 0xfabrica/muster#6]"))
        #expect(leadPrompt.contains("+let maxRetries = 3"))
        #expect(fleetPrompt.contains("Fix retry backoff"))
        let authors = Set(model.room(room.id)?.messages.compactMap(\.author) ?? [])
        #expect(authors.contains(lead.id))
        #expect(authors.contains(fleet.id))
    }

    @Test func explicitReviewGitHubPRInjectsFocusAndContext() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let leadProvider = ScriptedProvider(text: "Security looks good.")
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { config, _ in
                config.name == "Anthropic" ? leadProvider : ScriptedProvider(text: "Agreed.")
            },
            fetchGitHubPR: { ref in
                GitHubPR.Summary(
                    reference: ref,
                    title: "Add Command Palette",
                    author: "ethan",
                    additions: 180,
                    deletions: 12,
                    changedFiles: 4,
                    diff: "+struct CommandPalette: View {}"
                )
            }
        )
        let lead = try #require(model.agents.first { $0.name == "Lead" })
        let fleet = try #require(model.agents.first { $0.name == "Fleet" })
        let room = model.addRoom(name: "Code", memberIDs: [lead.id, fleet.id])

        try await model.reviewGitHubPR("0xfabrica/muster#8", focus: "keyboard accessibility", in: room.id)
        await model.waitForRoom(room.id)

        let userMsg = try #require(model.room(room.id)?.messages.first { $0.role == .user })
        #expect(userMsg.content.contains("0xfabrica/muster#8: Add Command Palette (+180 / -12, 4 files)"))
        #expect(userMsg.content.contains("Focus: keyboard accessibility"))
        #expect(userMsg.context?.contains("+struct CommandPalette: View {}") == true)
    }
}
