import Foundation
import MusterCore
import Testing

/// GitHub's device flow endpoints, answering in turn.
final class FakeGitHub: @unchecked Sendable {
    private let lock = NSLock()
    var answers: [String]
    private(set) var asked: [URLRequest] = []

    init(answers: [String]) { self.answers = answers }

    func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let body: String = lock.withLock {
            asked.append(request)
            if request.url?.path == "/login/device/code" {
                return #"{"device_code":"dc-1","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#
            }
            return answers.isEmpty ? #"{"error":"expired_token"}"# : answers.removeFirst()
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

final class Waits: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var seconds: [Int] = []
    func pause(_ duration: Duration) async throws { lock.withLock { seconds.append(Int(duration.components.seconds)) } }
}

@Suite("Signing in to GitHub with a device code")
struct GitHubDeviceFlowTests {
    @Test func theCodeIsShownThenTheTokenArrives() async throws {
        let github = FakeGitHub(answers: [
            #"{"error":"authorization_pending"}"#,
            #"{"error":"slow_down","interval":10}"#,
            #"{"access_token":"gho_abc","token_type":"bearer","scope":"repo"}"#,
        ])
        let waits = Waits()
        let code = try await GitHubDeviceFlow.start(clientID: "Iv1.123", fetch: github.fetch)
        #expect(code.userCode == "WDJB-MJHT")
        #expect(code.verificationURL.absoluteString == "https://github.com/login/device")
        let token = try await GitHubDeviceFlow.poll(clientID: "Iv1.123", code: code, fetch: github.fetch, pause: waits.pause)
        #expect(token == "gho_abc")
        // It waits the interval GitHub asks for, and longer after a slow_down.
        #expect(waits.seconds == [5, 5, 10])
        let start = try #require(github.asked.first)
        #expect(String(decoding: start.httpBody ?? Data(), as: UTF8.self).contains("client_id=Iv1.123"))
    }

    @Test func aDenialOrAnExpiredCodeStops() async throws {
        let github = FakeGitHub(answers: [#"{"error":"access_denied"}"#])
        let code = try await GitHubDeviceFlow.start(clientID: "Iv1.123", fetch: github.fetch)
        await #expect(throws: GitHubDeviceFlow.Failure.denied) {
            try await GitHubDeviceFlow.poll(clientID: "Iv1.123", code: code, fetch: github.fetch, pause: Waits().pause)
        }
        let expired = FakeGitHub(answers: [])
        await #expect(throws: GitHubDeviceFlow.Failure.expired) {
            try await GitHubDeviceFlow.poll(clientID: "Iv1.123", code: code, fetch: expired.fetch, pause: Waits().pause)
        }
    }
}
