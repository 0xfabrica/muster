import Foundation

/// Routines in Calendar: the feed served on this Mac and switched on from the routines (ADR 0047).
extension AppModel {
    // MARK: Routines in the calendar

    private static let calendarFeedKey = "calendar-feed"

    public var calendarFeedOn: Bool { rest.calendarFeedPort != nil }

    /// Switches the routines' calendar on or off. On, it keeps its port and secret path, so a
    /// subscription made once keeps working.
    public func setCalendarFeed(_ on: Bool) async {
        if on {
            if secrets.secret(for: Self.calendarFeedKey) == nil {
                try? secrets.setSecret(UUID().uuidString.lowercased(), for: Self.calendarFeedKey)
            }
            state.calendarFeedPort = rest.calendarFeedPort ?? 0
            await startCalendarFeed()
        } else {
            calendarFeed?.stop()
            calendarFeed = nil
            calendarFeedURL = nil
            calendarFeedProblem = nil
            state.calendarFeedPort = nil
            try? secrets.setSecret(nil, for: Self.calendarFeedKey)
        }
        save()
    }

    /// Serves the feed if it is on. Safe to call again.
    public func startCalendarFeed() async {
        guard calendarFeed == nil, let port = rest.calendarFeedPort,
              let token = secrets.secret(for: Self.calendarFeedKey) else { return }
        let path = "/\(token)/routines.ics"
        do {
            let server = try await CalendarFeedServer.start(port: port, path: path) { [weak self] in
                await MainActor.run { self?.routinesCalendar() ?? "" }
            }
            calendarFeed = server
            calendarFeedProblem = nil
            calendarFeedURL = URL(string: "webcal://127.0.0.1:\(server.port)\(path)")
            if port != server.port {
                state.calendarFeedPort = server.port
                save()
            }
        } catch {
            calendarFeedProblem = "Port \(port) is taken by another app. Switch the calendar off and on for a new address."
        }
    }

    /// The routines as Calendar reads them.
    public func routinesCalendar() -> String {
        RoutineCalendar.ics(rest.routines, names: teammateNames, now: clock())
    }
}
