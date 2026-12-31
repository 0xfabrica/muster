import Foundation
#if os(macOS)
import CryptoKit

/// The key pair one remote workspace signs in with, made here and used nowhere else (ADR 0076). The
/// private half goes straight to the Keychain; it is never written to disk or put in the state.
struct RemoteKeyPair {
    /// The line the owner adds to that workspace's `authorized_keys`.
    let publicLine: String
    /// What `ssh-add` reads.
    let privateText: String

    init(comment: String) {
        let key = Curve25519.Signing.PrivateKey()
        let secret = key.rawRepresentation, open = key.publicKey.rawRepresentation
        let blob = SSHWire.blob(open)
        publicLine = "\(RemoteHostKey.kind) \(blob.base64EncodedString()) \(comment)"

        // The unencrypted "openssh-key-v1" layout: the Keychain is what protects it.
        var inner = SSHWire()
        let check = UInt32.random(in: .min ... .max)
        inner.number(check)
        inner.number(check)
        inner.string(Data(RemoteHostKey.kind.utf8))
        inner.string(open)
        inner.string(secret + open)
        inner.string(Data(comment.utf8))
        var pad: UInt8 = 1
        while inner.data.count % 8 != 0 {
            inner.data.append(pad)
            pad += 1
        }
        var outer = SSHWire(data: Data("openssh-key-v1\0".utf8))
        outer.string(Data("none".utf8))
        outer.string(Data("none".utf8))
        outer.string(Data())
        outer.number(1)
        outer.string(blob)
        outer.string(inner.data)
        privateText = "-----BEGIN OPENSSH PRIVATE KEY-----\n"
            + outer.data.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
            + "\n-----END OPENSSH PRIVATE KEY-----\n"
    }
}
#endif

/// SSH's own way of writing numbers and strings.
private struct SSHWire {
    var data = Data()

    mutating func number(_ value: UInt32) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
    mutating func string(_ value: Data) {
        number(UInt32(value.count))
        data.append(value)
    }

    static func blob(_ key: Data) -> Data {
        var wire = SSHWire()
        wire.string(Data(RemoteHostKey.kind.utf8))
        wire.string(key)
        return wire.data
    }
}

/// The key a machine proves it is itself with. The person compares its fingerprint once, and from
/// then on any other key is refused before Muster signs in.
public struct RemoteHostKey: Equatable, Hashable, Sendable {
    static let kind = "ssh-ed25519"
    let blob: Data

    /// Reads `ssh-ed25519 AAAA… [comment]`. Only Ed25519: it is what the recipe sets up.
    public init?(line: String) {
        let parts = line.split(whereSeparator: \.isWhitespace)
        guard parts.count >= 2, parts[0] == Self.kind, let blob = Data(base64Encoded: String(parts[1])),
              blob.count == 51, blob == SSHWire.blob(blob.suffix(32)) else { return nil }
        self.blob = blob
    }

    public var line: String { "\(Self.kind) \(blob.base64EncodedString())" }

    /// As `ssh-keygen -l` prints it, to compare with the one read on the machine itself.
    public var fingerprint: String {
        "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}

extension RemoteHostKey: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let key = RemoteHostKey(line: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an Ed25519 host key.")
        }
        self = key
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(line)
    }
}

/// Where a remote workspace's SSH server is. Every part is checked when it is made and again when it
/// is read back, so none can be taken for an option or for anything but what it is.
public struct RemoteEndpoint: Equatable, Hashable, Sendable {
    public let host: String
    public let port: Int
    public let user: String

    public init(host: String, port: Int, user: String) throws {
        guard host.count <= 253, host.wholeMatch(of: /[A-Za-z0-9](?:[A-Za-z0-9.\-]*[A-Za-z0-9])?|[0-9A-Fa-f:]*:[0-9A-Fa-f:.]*/) != nil else {
            throw RemoteError.badEndpoint("The server must be a name or an address, like box.example.com.")
        }
        guard (1...65_535).contains(port) else { throw RemoteError.badEndpoint("The port must be between 1 and 65535.") }
        guard user.wholeMatch(of: /[a-z_][a-z0-9_\-]{0,31}/) != nil else {
            throw RemoteError.badEndpoint("The user must be a plain Linux user name.")
        }
        self.host = host
        self.port = port
        self.user = user
    }
}

extension RemoteEndpoint: Codable {
    private enum CodingKeys: String, CodingKey { case host, port, user }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            host: container.decode(String.self, forKey: .host), port: container.decode(Int.self, forKey: .port),
            user: container.decode(String.self, forKey: .user)
        )
    }
}
