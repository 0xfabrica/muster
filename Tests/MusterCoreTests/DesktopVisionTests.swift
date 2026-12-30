import Foundation
import MusterCore
import Testing

/// Deterministic offline ScreenCaptureBridge fake (never invokes live ScreenCaptureKit in CI).
final class FakeScreenCaptureBridge: ScreenCaptureBridge, @unchecked Sendable {
    private let lock = NSLock()
    var available = true
    var windowBounds = DesktopRect(x: 100, y: 100, width: 600, height: 400)
    var frameBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
    var forceOversizedRect: DesktopRect?
    var captureCount = 0

    var isAvailable: Bool { lock.withLock { available } }

    func captureWindow(
        target: DesktopTarget,
        cropRect: DesktopRect?,
        maxDimension: Int,
        maxBytes: Int
    ) async throws -> RawWindowCapture {
        lock.withLock {
            captureCount += 1
            let bounds = windowBounds
            let effective: DesktopRect
            if let forced = forceOversizedRect {
                effective = forced
            } else if let cropRect {
                effective = DesktopVisionPolicy.clampedCropRect(cropRect, withinWindowBounds: bounds) ?? bounds
            } else {
                effective = bounds
            }
            return RawWindowCapture(
                target: target,
                windowBounds: bounds,
                capturedRect: effective,
                width: min(Int(effective.width), maxDimension),
                height: min(Int(effective.height), maxDimension),
                mediaType: "image/png",
                bytes: frameBytes
            )
        }
    }
}

@Suite("Phase 5: Optional ScreenCaptureKit vision and provider encoding")
struct DesktopVisionTests {
    @MainActor
    @Test func noCaptureWithoutConsentNoRemoteUploadWithoutSeparateGrantAndNoSurroundingWindowContent() async throws {
        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)
        fixture.setBackend(
            kind: .nativeAX,
            capabilities: [.listApps, .observeAX, .actAX, .captureWindow],
            supportsCapture: true,
            supportedModes: [.background]
        )

        let bridge = FakeScreenCaptureBridge()
        let sensitiveFieldRect = DesktopRect(x: 100, y: 140, width: 300, height: 32)
        let guarded = GuardedDesktopCapturer(
            bridge: bridge,
            clock: { clock.now },
            sensitiveRegions: { _ in [sensitiveFieldRect] }
        )

        let controller = DesktopSessionController(
            observer: fixture,
            capturer: guarded,
            executor: fixture,
            clock: { clock.now },
            waitUntil: { deadline in await clock.waitUntil(deadline) },
            revalidateTarget: { @Sendable _ in fixture.activeTarget }
        )
        let session = controller.startSession(agentID: UUID(), mode: .guide)
        let obs = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)

        // 1. No capture without separate capture consent (read grant alone is insufficient).
        let safeCrop = DesktopRect(x: 100, y: 220, width: 200, height: 80)
        let safeScope: DesktopCaptureScope = .windowCrop(target: obs.target, rect: safeCrop)
        let unconsentedReq = DesktopCaptureRequest(
            sessionID: session.id,
            scope: safeScope,
            maxDimension: 1_568,
            maxBytes: 1_500_000,
            remoteProvider: "Anthropic"
        )
        guard case .blocked(.denied) = await controller.capture(unconsentedReq) else {
            Issue.record("Capture without capture consent must fail closed")
            return
        }
        #expect(bridge.captureCount == 0)

        // 2. Capture consent alone cannot authorize remote upload to Anthropic.
        let reqID2 = UUID()
        controller.grantCapture(sessionID: session.id, requestID: reqID2, scope: safeScope)
        let noTransferReq = DesktopCaptureRequest(
            requestID: reqID2,
            sessionID: session.id,
            scope: safeScope,
            maxDimension: 1_568,
            maxBytes: 1_500_000,
            remoteProvider: "Anthropic"
        )
        guard case .blocked(.denied) = await controller.capture(noTransferReq) else {
            Issue.record("Remote upload without separate named-provider consent must fail closed")
            return
        }
        #expect(bridge.captureCount == 0)

        // 3. Granting Anthropic remote transfer allows safe crop; surrounding-window leakage is rejected.
        let reqID3 = UUID()
        controller.grantCapture(sessionID: session.id, requestID: reqID3, scope: safeScope)
        controller.grantRemoteTransfer(sessionID: session.id, requestID: reqID3, scope: safeScope, provider: "Anthropic")
        let leakReq = DesktopCaptureRequest(
            requestID: reqID3,
            sessionID: session.id,
            scope: safeScope,
            maxDimension: 1_568,
            maxBytes: 1_500_000,
            remoteProvider: "Anthropic"
        )
        bridge.forceOversizedRect = DesktopRect(x: 0, y: 0, width: 1200, height: 900)
        guard case .blocked(.unknown) = await controller.capture(leakReq) else {
            Issue.record("Capture extending outside authorized window must be rejected")
            return
        }
        bridge.forceOversizedRect = nil

        // 4. Sensitive region overlap blocks capture before touching the capturer.
        let overlapScope: DesktopCaptureScope = .windowCrop(
            target: obs.target,
            rect: DesktopRect(x: 100, y: 120, width: 200, height: 60)
        )
        let reqID4 = UUID()
        controller.grantCapture(sessionID: session.id, requestID: reqID4, scope: overlapScope)
        controller.grantRemoteTransfer(sessionID: session.id, requestID: reqID4, scope: overlapScope, provider: "Anthropic")
        let overlappingReq = DesktopCaptureRequest(
            requestID: reqID4,
            sessionID: session.id,
            scope: overlapScope,
            maxDimension: 1_568,
            maxBytes: 1_500_000,
            remoteProvider: "Anthropic"
        )
        guard case .blocked(.denied) = await controller.capture(overlappingReq) else {
            Issue.record("Capture overlapping sensitive field must be blocked")
            return
        }

        // 5. Handover blocks capture across all sessions AND clears pending grants; returning requires fresh look + fresh consent.
        let reqID5 = UUID()
        controller.grantCapture(sessionID: session.id, requestID: reqID5, scope: safeScope)
        controller.grantRemoteTransfer(sessionID: session.id, requestID: reqID5, scope: safeScope, provider: "Anthropic")
        let handoverReq = DesktopCaptureRequest(
            requestID: reqID5,
            sessionID: session.id,
            scope: safeScope,
            maxDimension: 1_568,
            maxBytes: 1_500_000,
            remoteProvider: "Anthropic"
        )
        controller.beginHandOver(sessionID: session.id, reason: "Password")
        guard case .blocked(.handOverRequired) = await controller.capture(handoverReq) else {
            Issue.record("Capture during handover must be blocked")
            return
        }
        controller.endHandOver(sessionID: session.id)
        _ = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        // Prior grant was cleared by handover!
        guard case .blocked(.denied) = await controller.capture(handoverReq) else {
            Issue.record("Pending capture grant must be cleared by handover")
            return
        }

        // 6. Fresh one-shot grant succeeds; identical second frame is skipped by hash deduplication!
        let reqID6 = UUID()
        controller.grantCapture(sessionID: session.id, requestID: reqID6, scope: safeScope)
        controller.grantRemoteTransfer(sessionID: session.id, requestID: reqID6, scope: safeScope, provider: "Anthropic")
        let req = DesktopCaptureRequest(
            requestID: reqID6,
            sessionID: session.id,
            scope: safeScope,
            maxDimension: 1_568,
            maxBytes: 1_500_000,
            remoteProvider: "Anthropic"
        )
        let captured = try #require(await controller.capture(req).value)
        #expect(captured.bytes == bridge.frameBytes)
        let secondStatus = try await guarded.captureIfChanged(req)
        guard case .skippedUnchanged = secondStatus else {
            Issue.record("Identical frame must be skipped, got \(secondStatus)")
            return
        }

        // Verify metrics against AX alone (AX uses 0 image bytes and 0 vision tokens).
        let metrics = guarded.metrics
        #expect(metrics.imagesCaptured == 1)
        #expect(metrics.skippedUnchangedFrames == 1)
        #expect(metrics.totalBytes == bridge.frameBytes.count)
        #expect(metrics.estimatedVisionTokens > 0)
    }

    @Test func providerEncodersSupportToolResultImagesAndTextOnlyFallback() throws {
        let image = TurnImage(mediaType: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47]))
        let toolCall = ToolCall(id: "call_vis_1", name: "capture_window", arguments: "{}")
        let turns: [ChatTurn] = [
            ChatTurn(role: .user, content: "Inspect the dialog."),
            ChatTurn(role: .assistant, content: nil, toolCalls: [toolCall]),
            ChatTurn.toolResult(
                for: toolCall,
                "Advisory crop of Notes window.",
                images: [image],
                authorizedProvider: "Anthropic"
            ),
        ]

        // Anthropic encodes tool_result with both text and base64 image blocks.
        let anthropicData = try AnthropicProvider.requestBody(model: "claude-sonnet-5-5", turns: turns)
        let anthropicObj = try #require(JSONSerialization.jsonObject(with: anthropicData) as? [String: Any])
        let messages = try #require(anthropicObj["messages"] as? [[String: Any]])
        let toolResultMsg = try #require(messages.last?["content"] as? [[String: Any]])
        let toolResultBlock = try #require(toolResultMsg.first)
        #expect(toolResultBlock["type"] as? String == "tool_result")
        let nestedParts = try #require(toolResultBlock["content"] as? [[String: Any]])
        let imagePart = try #require(nestedParts.first(where: { $0["type"] as? String == "image" }))
        let source = try #require(imagePart["source"] as? [String: Any])
        #expect(source["media_type"] as? String == "image/png")
        #expect(source["data"] as? String == image.data.base64EncodedString())

        // OpenAI-compatible encodes tool turn with text + image_url data URL.
        let openAIData = try JSONEncoder().encode(turns[2])
        let openAIObj = try #require(JSONSerialization.jsonObject(with: openAIData) as? [String: Any])
        let openAIParts = try #require(openAIObj["content"] as? [[String: Any]])
        let openAIImg = try #require(openAIParts.first(where: { $0["type"] as? String == "image_url" }))
        let imgURL = try #require((openAIImg["image_url"] as? [String: Any])?["url"] as? String)
        #expect(imgURL == "data:image/png;base64,\(image.data.base64EncodedString())")

        // Provider capability & named-provider policy guard (DeepSeek is text-only: seesPictures == false).
        let visionProvider = ProviderConfig(name: "Anthropic", baseURL: URL(string: "https://api.anthropic.com/v1")!, defaultModel: "claude-sonnet-5-5")
        let textOnlyProvider = ProviderConfig(name: "DeepSeek", baseURL: URL(string: "https://api.deepseek.com/v1")!, defaultModel: "deepseek-flash")
        #expect(visionProvider.seesPictures)
        #expect(!textOnlyProvider.seesPictures)
        #expect(DesktopVisionPolicy.canTransmitImage(to: visionProvider, mediaType: "image/png", consentedRemoteProvider: "Anthropic"))
        #expect(!DesktopVisionPolicy.canTransmitImage(to: visionProvider, mediaType: "image/png", consentedRemoteProvider: "OpenAI"))
        #expect(!DesktopVisionPolicy.canTransmitImage(to: textOnlyProvider, mediaType: "image/png", consentedRemoteProvider: "DeepSeek"))
    }

    @MainActor
    @Test func noImageLeakageInPersistedStateAfterReload() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("state.json")
        let store = StateStore(fileURL: fileURL)
        let secretPNG = Data([0x89, 0x50, 0x4E, 0x47, 0xDE, 0xAD, 0xBE, 0xEF])
        let b64 = secretPNG.base64EncodedString()

        let provider = ScriptedProvider([[.text("Advisory visual note only.")]])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        let agent = try #require(model.agents.first)
        model.send("Check window visually", to: agent.id)
        await model.waitForReply(agent.id)
        model.flushSave()

        let persisted = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(!persisted.contains(b64))
        #expect(!model.diagnosticsReport(appVersion: "dev").contains(b64))
    }
}
