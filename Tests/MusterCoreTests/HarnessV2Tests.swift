import Foundation
@testable import MusterCore
import Testing

@Suite("Harness v2: checks, hooks, noise trimming & media workflow", .serialized)
struct HarnessV2Tests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hv2-\(UUID().uuidString)")
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    private func folder(_ name: String) throws -> URL {
        let url = directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - ProjectCheck

    @Test func projectCheckRecognisesSwiftTestsGoPackageManagersAndPytest() throws {
        defer { try? FileManager.default.removeItem(at: directory) }

        let swiftTests = try folder("swift-tests")
        try "// package".write(to: swiftTests.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: swiftTests.appendingPathComponent("Tests"), withIntermediateDirectories: true)
        #expect(ProjectCheck.command(in: swiftTests) == "swift test")

        let goRepo = try folder("go-repo")
        try "module example.com/app\n".write(to: goRepo.appendingPathComponent("go.mod"), atomically: true, encoding: .utf8)
        #expect(ProjectCheck.command(in: goRepo) == "go test ./...")

        let pnpmRepo = try folder("pnpm-repo")
        try #"{"scripts":{"test":"vitest run"}}"#.write(to: pnpmRepo.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "lockfileVersion: '9.0'\n".write(to: pnpmRepo.appendingPathComponent("pnpm-lock.yaml"), atomically: true, encoding: .utf8)
        #expect(ProjectCheck.command(in: pnpmRepo) == "pnpm test")

        let bunRepo = try folder("bun-repo")
        try #"{"scripts":{"test":"bun test"}}"#.write(to: bunRepo.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "".write(to: bunRepo.appendingPathComponent("bun.lock"), atomically: true, encoding: .utf8)
        #expect(ProjectCheck.command(in: bunRepo) == "bun test")

        let yarnRepo = try folder("yarn-repo")
        try #"{"scripts":{"test":"jest"}}"#.write(to: yarnRepo.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "".write(to: yarnRepo.appendingPathComponent("yarn.lock"), atomically: true, encoding: .utf8)
        #expect(ProjectCheck.command(in: yarnRepo) == "yarn test")

        let uvRepo = try folder("uv-repo")
        try "[project]\nname = \"demo\"\n".write(to: uvRepo.appendingPathComponent("pyproject.toml"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: uvRepo.appendingPathComponent("tests"), withIntermediateDirectories: true)
        try "".write(to: uvRepo.appendingPathComponent("uv.lock"), atomically: true, encoding: .utf8)
        #expect(ProjectCheck.command(in: uvRepo) == "uv run pytest")

        let pytestRepo = try folder("pytest-repo")
        try "[pytest]\n".write(to: pytestRepo.appendingPathComponent("pytest.ini"), atomically: true, encoding: .utf8)
        #expect(ProjectCheck.command(in: pytestRepo) == "pytest")
    }

    @MainActor
    @Test func verificationRequiresTheActualCheckAndItsFinalStatus() {
        for command in ["echo npm test", "pnpm test", "npm test || true", "npm test | head"] {
            let call = ToolCall(id: "1", name: "run_command", arguments: #"{"command":"\#(command)"}"#)
            #expect(!AppModel.runsCheck(call, check: "npm test"))
        }
        for output in ["", "passed", "[stopped]", "[exit code: 0]\n[exit code: 1]", "[exit code: 0]\n[stopped]"] {
            #expect(!ToolLoopHooks.checkPassed(output))
        }
    }

    // MARK: - ToolLoopHooks

    @Test func toolLoopHooksReturnTargetedHintsForCodingAndVideoTraps() {
        let readMissing = ToolCall(id: "0", name: "read_file", arguments: #"{"path":"Missing.swift"}"#)
        #expect(ToolLoopHooks.postToolHint(for: readMissing, result: "Error: file not found: Missing.swift")?.contains("find_files") == true)

        let editFail = ToolCall(id: "1", name: "edit_file", arguments: #"{"path":"A.swift"}"#)
        let editHint = ToolLoopHooks.postToolHint(for: editFail, result: "Error: old_text not found in A.swift")
        #expect(editHint?.contains("read_file") == true)
        #expect(ToolLoopHooks.postToolHint(for: editFail, result: "Edited A.swift.") == nil)

        let shellCat = ToolCall(id: "2", name: "run_command", arguments: #"{"command":"cat Sources/App.swift"}"#)
        #expect(ToolLoopHooks.postToolHint(for: shellCat, result: "import Foundation\n[exit code: 0]")?.contains("read_file") == true)
        let shellCdCat = ToolCall(id: "2b", name: "run_command", arguments: #"{"command":"cd Sources && rg foo"}"#)
        #expect(ToolLoopHooks.postToolHint(for: shellCdCat, result: "match\n[exit code: 0]")?.contains("read_file") == true)

        let shellBuildOk = ToolCall(id: "3", name: "run_command", arguments: #"{"command":"swift build"}"#)
        #expect(ToolLoopHooks.postToolHint(for: shellBuildOk, result: "Build complete!\n[exit code: 0]") == nil)

        let shellBuildErr = ToolCall(id: "4", name: "run_command", arguments: #"{"command":"swift build"}"#)
        #expect(ToolLoopHooks.postToolHint(for: shellBuildErr, result: "Sources/A.swift:4:1: error: cannot find 'x'\n[exit code: 1]")?.contains("first reported error") == true)

        let shellSandbox = ToolCall(id: "5", name: "run_command", arguments: #"{"command":"touch /etc/hosts"}"#)
        #expect(ToolLoopHooks.postToolHint(for: shellSandbox, result: "touch: /etc/hosts: Operation not permitted\n[exit code: 1]")?.contains("sandbox fence") == true)

        let videoQueued = ToolCall(id: "6", name: "picsart__generate_video", arguments: #"{"prompt":"drone shot"}"#)
        let queuedHint = ToolLoopHooks.postToolHint(for: videoQueued, result: #"{"generation_id":"gen_42","status":"queued"}"#)
        #expect(queuedHint?.contains("Poll its job") == true)

        let pending = #"{"status":"IN_QUEUE","input":"https://example.org/401.mp4","video_url":null}"#
        #expect(ToolLoopHooks.postToolHint(for: videoQueued, result: pending) == queuedHint)
        let failed = #"{"status":"failed","request_id":"402","video_url":null}"#
        #expect(ToolLoopHooks.postToolHint(for: videoQueued, result: failed)?.contains("failed generation") == true)

        let videoDone = ToolCall(id: "7", name: "higgsfield__generate_video", arguments: #"{"prompt":"cinematic dolly"}"#)
        let doneHint = ToolLoopHooks.postToolHint(for: videoDone, result: #"{"status":"completed","video_url":"https://cdn.higgsfield.ai/out.mp4"}"#)
        #expect(doneHint?.contains("expires") == true)

        let billingErr = ToolCall(id: "8", name: ConnectorTools.slug("fal.ai") + "__run", arguments: #"{}"#)
        let billingHint = ToolLoopHooks.postToolHint(for: billingErr, result: "Error: 402 insufficient credits")
        #expect(billingHint?.contains("Stop retrying") == true)

        let canvaDone = ToolCall(id: "9", name: "canva__create_design", arguments: #"{}"#)
        let canvaHint = ToolLoopHooks.postToolHint(for: canvaDone, result: #"{"url":"https://www.canva.com/design/DAG123/edit"}"#)
        #expect(canvaHint?.contains("Canva design") == true)

        #expect(ToolLoopHooks.checkPassed("ok\n[exit code: 0]"))
        #expect(!ToolLoopHooks.checkPassed("boom\n[exit code: 1]"))
        #expect(!ToolLoopHooks.checkPassed("[timed out after 60s]"))
        #expect(!ToolLoopHooks.checkPassed("Error: command refused"))
    }

    // MARK: - Build output noise trimming

    @Test func cleanCommandOutputStripsANSIAndCollapsesProgressWhileKeepingErrors() {
        let progress = (1...14).map { "[\($0)/14] Compiling Module File\($0).swift" }.joined(separator: "\n")
        let raw = "\u{1B}[32mBuilding for debugging...\u{1B}[0m\n\(progress)\n\u{1B}[31mSources/Foo.swift:9:5: error: type mismatch\u{1B}[0m\n[exit code: 1]"

        let cleaned = ToolOutput.cleanCommandOutput(raw)
        #expect(!cleaned.contains("\u{1B}["))
        #expect(cleaned.contains("[… 11 build/progress lines omitted …]"))
        #expect(cleaned.contains("Sources/Foo.swift:9:5: error: type mismatch"))
        #expect(cleaned.contains("[exit code: 1]"))

        let spinner = "Fetching 10%\rFetching 50%\rFetching 100%\nDone\r\n[exit code: 0]"
        let collapsed = ToolOutput.cleanCommandOutput(spinner)
        #expect(collapsed == "Fetching 100%\nDone\n[exit code: 0]")
    }

    // MARK: - End-to-end harness behavior

    @MainActor
    @Test(.needsAMac) func failingProjectCheckDoesNotSilenceTheVerificationNudge() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = try folder("broken-swift")
        try "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"Broken\")\n"
            .write(to: project.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let scripts = project.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        try "#!/bin/sh\necho 'Sources/A.swift:1:1: error: broken'\nexit 1\n"
            .write(to: scripts.appendingPathComponent("test.sh"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scripts.appendingPathComponent("test.sh").path)
        try "let x = 1\n".write(to: project.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)

        let provider = ScriptedProvider([
            [call("edit_file", #"{"path":"A.swift","old_text":"let x = 1","new_text":"let x = 2"}"#, id: "c1")],
            [call("run_command", #"{"command":"./scripts/test.sh","reason":"verify"}"#, id: "c2")],
            [.text("Looks done.")],
            [.text("The check failed with exit code 1.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, pause: { _ in })
        let agent = try #require(model.agents.first)
        model.setProject(project, for: agent.id)
        var full = try #require(model.agent(agent.id))
        full.fullAccess = true
        model.updateAgent(full)

        model.send("update x", to: agent.id)
        await model.waitForReply(agent.id)

        let command = try #require(model.messages(for: agent.id).compactMap(\.activity).last { $0.kind == .command })
        #expect(command.commandExitCode == 1)
        #expect(command.status == .failed)
        #expect(!command.folds)

        // After the failing check, the model got both the first-error hook hint and the verification nudge.
        let thirdRequestTurns = provider.received[2].turns
        #expect(thirdRequestTurns.contains { ($0.content ?? "").contains("first reported error") })
        let fourthRequestTurns = try #require(provider.received.dropFirst(3).first?.turns)
        #expect(fourthRequestTurns.contains { ($0.content ?? "").contains("have not run the project check since") })
    }

    @MainActor
    @Test func rememberSupportsOptionalCueFormatting() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("remember", #"{"cue":"generating vertical ads","fact":"use 9:16 keyframes before image-to-video"}"#)],
            [.text("Saved.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        let agent = try #require(model.agents.first)

        model.send("remember that for vertical ads", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(model.memories(of: agent.id).map(\.text) == ["When generating vertical ads: use 9:16 keyframes before image-to-video"])
    }

    // MARK: - SkillCatalog & code/video teammate templates

    @MainActor
    @Test func starterSkillsAndCodeVideoTemplatesInstallAndWireCleanly() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(Set(SkillCatalog.templates.map(\.id)).count == SkillCatalog.templates.count)
        for template in SkillCatalog.templates {
            #expect(template.id == template.id.lowercased())
            let parsed = try #require(SkillLibrary.parse(template.skillMarkdown), "Invalid front matter in \(template.id)")
            #expect(!parsed.description.isEmpty)
            #expect(!parsed.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        for teammate in TeammateCatalog.templates {
            for skillID in teammate.skills {
                #expect(SkillCatalog.template(id: skillID) != nil, "\(teammate.id): missing starter skill \(skillID)")
            }
        }

        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        // Add Higgsfield, Picsart, and fal.ai to the crew first.
        for connectorID in ["higgsfield", "picsart", "fal"] {
            let connectorTemplate = try #require(ConnectorCatalog.template(id: connectorID))
            model.addConnector(connectorTemplate.makeConnector())
        }

        let directorTemplate = try #require(TeammateCatalog.template(id: "video-director"))
        let director = model.addAgent(from: directorTemplate)
        #expect(director.connectors.count == 3)
        #expect(director.skills == ["video-production", "video-ad-reels"])
        let shotSheet = model.skillLibrary.read("templates/shot-sheet.md", in: "video-production")
        #expect(shotSheet?.contains("# Shot Sheet") == true)

        // Teaching Code Builder to an existing teammate installs and attaches its skills once.
        let builderTemplate = try #require(TeammateCatalog.template(id: "code-builder"))
        let lead = try #require(model.agents.first)
        let firstTeach = model.teach(builderTemplate, to: lead.id)
        #expect(firstTeach.instructions)
        #expect(firstTeach.skills == 2)
        #expect(model.agent(lead.id)?.skills.contains("code-ship") == true)
        #expect(model.agent(lead.id)?.skills.contains("debug-root-cause") == true)
        #expect(model.teach(builderTemplate, to: lead.id).isEmpty)
    }

    @MainActor
    @Test func startupCrewsCustomCrewBuilderAndCanvaSearchWorkCleanly() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(ConnectorCatalog.search("canvas").map(\.id).contains("canva"))

        #expect(Set(CrewCatalog.templates.map(\.id)).count == CrewCatalog.templates.count)
        for crew in CrewCatalog.templates where crew.id != "code-review" {
            #expect(!crew.resolvedTeammates.isEmpty, "\(crew.id) has no teammates")
            #expect(crew.resolvedTeammates.count == crew.teammateIDs.count, "\(crew.id) references missing teammate")
        }

        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        for connectorID in ["canva", "higgsfield", "picsart", "fal", "github"] {
            let template = try #require(ConnectorCatalog.template(id: connectorID))
            model.addConnector(template.makeConnector())
        }

        let studio = try #require(CrewCatalog.template(id: "creative-video-studio"))
        let studioRoom = model.addCrew(from: studio)
        #expect(studioRoom.name == "Creative Studio")
        #expect(studioRoom.memberIDs.count == 4)
        #expect(model.selectedRoomID == studioRoom.id)
        let members = studioRoom.memberIDs.compactMap { model.agent($0) }
        #expect(members.map(\.name) == ["CMO & Growth Lead", "Video Director", "Canva & Visual Designer", "Ad & Reel Studio"])
        #expect(members.contains { $0.name == "Canva & Visual Designer" && !$0.connectors.isEmpty })
        #expect(members.contains { $0.name == "Video Director" && $0.skills.contains("video-production") })

        let custom = model.addCustomCrew(
            name: "Launch Pod",
            templateIDs: ["cto-architect", "devops-cicd", "cmo-growth", "cto-architect"]
        )
        #expect(custom.name == "Launch Pod")
        #expect(custom.memberIDs.count == 3)
        #expect(model.selectedRoomID == custom.id)
    }
}

@Test func commandPreviewKeepsTheFirstDiagnosticAndLastEightLines() {
    let output = (1...100).map { "Line \($0)" }.joined(separator: "\n")
    let preview = CommandPreview("[exit code: 0]\nfile.swift:8: error: missing value\n" + output)
    #expect(preview.diagnostic == "file.swift:8: error: missing value")
    #expect(preview.tail.hasSuffix("Line 100"))
    #expect(preview.tail.split(separator: "\n").count == 8)
    #expect(CommandPreview("").diagnostic == nil)
}
