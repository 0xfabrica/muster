import Foundation
#if os(macOS)
import Network
#endif

/// The routines as a calendar the person subscribes to: each daily routine an event that repeats
/// on its days, each wake-up a single event. Paused routines stay out, and so do repeats every few
/// minutes or hours, which would bury the calendar.
public enum RoutineCalendar {
    /// How long each event looks on the calendar; a run has no real length.
    static let eventMinutes = 15

    public static func ics(_ routines: [Routine], names: [UUID: String], now: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        var lines = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//Muster//Routines//EN",
            "CALSCALE:GREGORIAN",
            "X-WR-CALNAME:Muster routines",
            // Calendar asks again every 15 minutes while it can reach Muster.
            "REFRESH-INTERVAL;VALUE=DURATION:PT15M",
            "X-PUBLISHED-TTL:PT15M",
        ]
        for routine in routines where shows(routine) {
            let who = names[routine.agentID] ?? "A teammate"
            lines += ["BEGIN:VEVENT", "UID:\(routine.id.uuidString)@muster", "DTSTAMP:\(utc(now))"]
            switch routine.schedule.kind {
            case .daily:
                // Floating local times: 08:00 stays 08:00 across a change of clocks, as the routine does.
                let first = routine.nextRun
                let start = calendar.date(bySettingHour: routine.schedule.hour, minute: routine.schedule.minute, second: 0, of: first) ?? first
                lines.append("DTSTART:\(local(start, calendar))")
                lines.append("DTEND:\(local(start.addingTimeInterval(Double(eventMinutes * 60)), calendar))")
                lines.append("RRULE:" + rule(routine.schedule))
            case .once, .interval:
                lines.append("DTSTART:\(utc(routine.nextRun))")
                lines.append("DTEND:\(utc(routine.nextRun.addingTimeInterval(Double(eventMinutes * 60))))")
            }
            lines.append("SUMMARY:" + escape("\(routine.title) · \(who)"))
            let first = routine.instructions.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
            if !first.isEmpty { lines.append("DESCRIPTION:" + escape(first)) }
            lines.append("END:VEVENT")
        }
        lines.append("END:VCALENDAR")
        return lines.map(fold).joined(separator: "\r\n") + "\r\n"
    }

    /// Which routines appear.
    public static func shows(_ routine: Routine) -> Bool {
        routine.enabled && routine.schedule.kind != .interval
    }

    static func rule(_ schedule: Schedule) -> String {
        let days = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
        guard !schedule.weekdays.isEmpty, schedule.weekdays.count < 7 else { return "FREQ=DAILY" }
        return "FREQ=WEEKLY;BYDAY=" + schedule.weekdays.sorted().map { days[$0 - 1] }.joined(separator: ",")
    }

    static func utc(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return format.string(from: date)
    }

    static func local(_ date: Date, _ calendar: Calendar) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = calendar.timeZone
        format.dateFormat = "yyyyMMdd'T'HHmmss"
        return format.string(from: date)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    /// Lines longer than 75 bytes continue on the next, after a space (RFC 5545).
    static func fold(_ line: String) -> String {
        var out = "", count = 0
        for character in line {
            let size = String(character).utf8.count
            if count + size > 75 {
                out += "\r\n "
                count = 1
            }
            out.append(character)
            count += size
        }
        return out
    }
}

#if os(macOS)
/// Serves one calendar at a secret path on 127.0.0.1, for Calendar to subscribe to while Muster
/// runs. Nothing is reachable from another machine; every other path is a 404.
public final class CalendarFeedServer: @unchecked Sendable {
    public let port: UInt16
    private let listener: NWListener
    private let path: String
    private let body: @Sendable () async -> String

    private init(listener: NWListener, port: UInt16, path: String, body: @escaping @Sendable () async -> String) {
        self.listener = listener
        self.port = port
        self.path = path
        self.body = body
    }

    deinit { listener.cancel() }

    public func stop() { listener.cancel() }

    /// Listens on `port` (0 for any free one) on the loopback interface only.
    public static func start(port: UInt16, path: String, body: @escaping @Sendable () async -> String) async throws -> CalendarFeedServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "muster.calendar-feed")
        let bound: UInt16 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let resumed = Once()
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: if resumed.first() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                    case let .waiting(error):
                        listener.cancel()
                        if resumed.first() { continuation.resume(throwing: error) }
                    case let .failed(error): if resumed.first() { continuation.resume(throwing: error) }
                    case .cancelled: if resumed.first() { continuation.resume(throwing: CancellationError()) }
                    default: break
                    }
                }
                listener.newConnectionHandler = { $0.cancel() }
                listener.start(queue: queue)
            }
        } onCancel: {
            listener.cancel()
        }
        let server = CalendarFeedServer(listener: listener, port: bound, path: path, body: body)
        listener.newConnectionHandler = { [weak server] connection in server?.handle(connection, on: queue) }
        return server
    }

    private func handle(_ connection: NWConnection, on queue: DispatchQueue) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { return connection.cancel() }
            let request = String(decoding: data ?? Data(), as: UTF8.self)
            let target = request.split(separator: " ", maxSplits: 2).dropFirst().first.map(String.init) ?? ""
            let found = target == self.path
            let body = self.body
            Task {
                let text = found ? await body() : "Not here."
                let head = found ? "200 OK\r\nContent-Type: text/calendar; charset=utf-8" : "404 Not Found\r\nContent-Type: text/plain"
                let response = "HTTP/1.1 \(head)\r\nContent-Length: \(text.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n\(text)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }
}
#endif
