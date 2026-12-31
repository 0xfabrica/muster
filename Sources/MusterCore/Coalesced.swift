import Foundation
import Observation

/// A provider's stream read off the main actor and handed over in as few pieces as possible.
/// Words wait in a queue, joined into one `.text`; everything else keeps its order. The reader
/// on the main actor takes all that is waiting each time it comes back, so a window that is slow
/// to draw gets bigger pieces, not a backlog: the answer ends when the provider ends, and the
/// window catches up in one draw (ADR 0037). Reading word by word on the main actor had made a
/// busy window throttle the stream itself.
public struct Coalesced: AsyncSequence, Sendable {
    public typealias Element = StreamEvent

    private let source: AsyncThrowingStream<StreamEvent, Error>
    private let interval: Duration

    public init(_ source: AsyncThrowingStream<StreamEvent, Error>, every interval: Duration = .milliseconds(50)) {
        self.source = source
        self.interval = interval
    }

    public static func stream(_ source: AsyncThrowingStream<StreamEvent, Error>, every interval: Duration = .milliseconds(50)) -> Coalesced {
        Coalesced(source, every: interval)
    }

    public func makeAsyncIterator() -> Iterator {
        let queue = Queue(interval: interval)
        let source = source
        let reader = Task.detached {
            do {
                for try await event in source { queue.append(event) }
                queue.end(nil)
            } catch {
                queue.end(error)
            }
        }
        return Iterator(queue: queue, reader: reader)
    }

    public struct Iterator: AsyncIteratorProtocol {
        let queue: Queue
        let reader: Task<Void, Never>

        public mutating func next() async throws -> StreamEvent? {
            try await withTaskCancellationHandler {
                try await queue.next()
            } onCancel: { [reader, queue] in
                reader.cancel()
                queue.end(CancellationError())
            }
        }
    }

    /// What has arrived and not been taken yet. Locked, not an actor, so a reader that finds
    /// something waiting takes it without suspending, and so without a draw in between.
    public final class Queue: @unchecked Sendable {
        private let lock = NSLock()
        private let interval: Duration
        private var items: [StreamEvent] = []
        private var ended = false
        private var failure: Error?
        private var waiter: CheckedContinuation<Void, Never>?
        private var lastHandOver = ContinuousClock.now

        init(interval: Duration) {
            self.interval = interval
        }

        func append(_ event: StreamEvent) {
            lock.lock()
            switch event {
            case let .text(piece):
                if case let .text(waiting)? = items.last {
                    items[items.count - 1] = .text(waiting + piece)
                } else {
                    items.append(event)
                }
            case let .thinking(piece):
                // Gathered like words, so the reasoning arrives whole for the person to read.
                if case let .thinking(waiting)? = items.last {
                    items[items.count - 1] = .thinking(waiting + piece)
                } else {
                    items.append(event)
                }
            case .toolCall, .localTool, .planUsage, .usage:
                items.append(event)
            }
            // Words are handed over at most every `interval`; anything else at once.
            let isText = if case .text = event { true } else { false }
            let due = !isText || ContinuousClock.now - lastHandOver >= interval
            let resume = due ? takeWaiter() : nil
            lock.unlock()
            resume?.resume()
            if !due { scheduleWake() }
        }

        func end(_ error: Error?) {
            lock.lock()
            guard !ended else { lock.unlock(); return }
            ended = true
            failure = error
            let resume = takeWaiter()
            lock.unlock()
            resume?.resume()
        }

        private enum Taken {
            case item(StreamEvent), finished(Error?), early(Duration), none
        }

        func next() async throws -> StreamEvent? {
            while true {
                let taken: Taken = lock.withLock {
                    // Words alone wait out the interval even when the reader is back early: a
                    // window quick to draw came back at once for each few words, 100 times a
                    // second, and every one redrew it. Anything else, or the end, goes at once.
                    if case .text? = items.first, items.count == 1, !ended {
                        let since = ContinuousClock.now - lastHandOver
                        if since < interval { return .early(interval - since) }
                    }
                    if !items.isEmpty {
                        lastHandOver = .now
                        return .item(items.removeFirst())
                    }
                    return ended ? .finished(failure) : .none
                }
                switch taken {
                case let .early(wait):
                    try await Task.sleep(for: wait)
                    continue
                case let .item(item): return item
                case let .finished(error):
                    if let error { throw error }
                    return nil
                case .none:
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        // Something may have come between the check and now.
                        let ready: Bool = lock.withLock {
                            if !items.isEmpty || ended { return true }
                            waiter = continuation
                            return false
                        }
                        if ready { continuation.resume() }
                    }
                }
            }
        }

        /// Called with the lock held.
        private func takeWaiter() -> CheckedContinuation<Void, Never>? {
            defer { waiter = nil }
            return waiter
        }

        private var wakeScheduled = false

        /// Words held back by the interval are handed over when it passes, even if no more come.
        private func scheduleWake() {
            lock.lock()
            guard !wakeScheduled else { lock.unlock(); return }
            wakeScheduled = true
            let wait = interval - (ContinuousClock.now - lastHandOver)
            lock.unlock()
            Task.detached { [self] in
                try? await Task.sleep(for: Swift.max(wait, .milliseconds(1)))
                let resume: CheckedContinuation<Void, Never>? = lock.withLock {
                    wakeScheduled = false
                    return items.isEmpty ? nil : takeWaiter()
                }
                resume?.resume()
            }
        }
    }
}

/// The words of one reply while they stream in. Its bubble watches this alone: written into the
/// conversation piece by piece, every piece made the whole chat build its rows again.
@Observable
public final class LiveText {
    public internal(set) var text = ""

    public init() {}
}
