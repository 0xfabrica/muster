#if canImport(FoundationNetworking)
import Foundation
@_exported import FoundationNetworking

/// The bytes of an answer as they arrive. Foundation on Linux has no `URLSession.bytes`, and every brain
/// streams (ADR 0002), so this gives the same call the same shape there.
struct HTTPBytes: AsyncSequence, Sendable {
    typealias Element = UInt8
    fileprivate let pieces: AsyncThrowingStream<Data, Error>

    struct AsyncIterator: AsyncIteratorProtocol {
        fileprivate var pieces: AsyncThrowingStream<Data, Error>.AsyncIterator
        private var piece = Data()
        private var at = 0

        fileprivate init(_ pieces: AsyncThrowingStream<Data, Error>.AsyncIterator) { self.pieces = pieces }

        mutating func next() async throws -> UInt8? {
            while at >= piece.count {
                guard let more = try await pieces.next() else {
                    // The stream ends quietly when its task is cancelled. A cut answer is not a whole one.
                    try Task.checkCancellation()
                    return nil
                }
                (piece, at) = (Data(more), 0)
            }
            defer { at += 1 }
            return piece[piece.startIndex + at]
        }
    }

    func makeAsyncIterator() -> AsyncIterator { AsyncIterator(pieces.makeAsyncIterator()) }

    /// Its lines without their ends, and without the empty ones, as `AsyncLineSequence` gives them.
    var lines: Lines { Lines(bytes: self) }

    struct Lines: AsyncSequence, Sendable {
        typealias Element = String
        fileprivate let bytes: HTTPBytes

        struct AsyncIterator: AsyncIteratorProtocol {
            fileprivate var bytes: HTTPBytes.AsyncIterator

            mutating func next() async throws -> String? {
                var line: [UInt8] = []
                while let byte = try await bytes.next() {
                    if byte != UInt8(ascii: "\n") {
                        line.append(byte)
                        continue
                    }
                    if line.last == UInt8(ascii: "\r") { line.removeLast() }
                    if !line.isEmpty { return String(decoding: line, as: UTF8.self) }
                }
                return line.isEmpty ? nil : String(decoding: line, as: UTF8.self)
            }
        }

        func makeAsyncIterator() -> AsyncIterator { AsyncIterator(bytes: bytes.makeAsyncIterator()) }
    }
}

extension URLSession {
    func bytes(for request: URLRequest) async throws -> (HTTPBytes, URLResponse) {
        let (pieces, out) = AsyncThrowingStream<Data, Error>.makeStream()
        let receiver = Receiver(out)
        // A session of its own: a task here cannot have its own delegate. It ends with its one task.
        let session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
        let task = session.dataTask(with: request)
        out.onTermination = { _ in task.cancel() }
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                receiver.waiting(continuation)
                task.resume()
                session.finishTasksAndInvalidate()
            }
        } onCancel: { task.cancel() }
        return (HTTPBytes(pieces: pieces), response)
    }

    private final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let out: AsyncThrowingStream<Data, Error>.Continuation
        private var response: CheckedContinuation<URLResponse, Error>?

        init(_ out: AsyncThrowingStream<Data, Error>.Continuation) { self.out = out }

        func waiting(_ continuation: CheckedContinuation<URLResponse, Error>) { lock.withLock { response = continuation } }
        private func take() -> CheckedContinuation<URLResponse, Error>? { lock.withLock { defer { response = nil }; return response } }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            take()?.resume(returning: response)
            completionHandler(.allow)
        }

        /// Not followed: the request carries a key, and it is for the place it was sent to.
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) { completionHandler(nil) }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { out.yield(data) }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            take()?.resume(throwing: error ?? URLError(.badServerResponse))
            out.finish(throwing: error)
        }
    }
}
#endif
