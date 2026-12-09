import Foundation

/// Signing in to GitHub with the person's own OAuth app and a device code: Muster shows a short
/// code, the person enters it at github.com/login/device, and GitHub hands back a token. No
/// secret and no redirect, so it suits a desktop app; the app must have Device Flow enabled.
public enum GitHubDeviceFlow {
    public struct Code: Equatable, Sendable {
        public let userCode: String
        public let verificationURL: URL
        let deviceCode: String
        let interval: Int
        public let expiresIn: Int
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case denied, expired, notEnabled
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .denied: "GitHub sign-in was declined."
            case .expired: "The code expired before it was entered. Sign in again for a new one."
            case .notEnabled: "Turn on Enable Device Flow in your GitHub OAuth app's settings, then sign in again."
            case let .failed(message): message
            }
        }
    }

    /// What the MCP server needs to read repositories, issues and pull requests.
    public static let scope = "repo read:org read:user"

    public static func start(clientID: String, scope: String = scope, fetch: HTTPFetch) async throws -> Code {
        let json = try await post("https://github.com/login/device/code", ["client_id": clientID, "scope": scope], fetch: fetch)
        if let error = json["error"] as? String {
            throw error == "device_flow_disabled" ? Failure.notEnabled : Failure.failed(json["error_description"] as? String ?? error)
        }
        guard let device = json["device_code"] as? String, let user = json["user_code"] as? String,
              let url = (json["verification_uri"] as? String).flatMap(URL.init(string:))
        else { throw Failure.failed("GitHub sent no code.") }
        return Code(userCode: user, verificationURL: url, deviceCode: device,
                    interval: json["interval"] as? Int ?? 5, expiresIn: json["expires_in"] as? Int ?? 900)
    }

    /// Asks every few seconds until the person has entered the code, then returns the token.
    public static func poll(
        clientID: String, code: Code, fetch: HTTPFetch,
        pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> String {
        var interval = code.interval
        while true {
            try await pause(.seconds(interval))
            try Task.checkCancellation()
            let json = try await post("https://github.com/login/oauth/access_token", [
                "client_id": clientID,
                "device_code": code.deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ], fetch: fetch)
            if let token = json["access_token"] as? String { return token }
            switch json["error"] as? String {
            case "authorization_pending": continue
            case "slow_down": interval = json["interval"] as? Int ?? interval + 5
            case "access_denied": throw Failure.denied
            case "expired_token": throw Failure.expired
            case "device_flow_disabled": throw Failure.notEnabled
            case let other: throw Failure.failed(json["error_description"] as? String ?? other ?? "GitHub did not answer.")
            }
        }
    }

    private static func post(_ address: String, _ form: [String: String], fetch: HTTPFetch) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var body = URLComponents()
        body.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = Data((body.percentEncodedQuery ?? "").utf8)
        let (data, _) = try await fetch(request)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}
