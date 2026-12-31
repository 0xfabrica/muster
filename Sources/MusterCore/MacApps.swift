import Foundation
#if os(macOS)
import Contacts
import EventKit
#endif

/// Apps on the Mac a teammate can use through Apple's own frameworks, each switched on in Settings.
public enum MacApp: String, Codable, CaseIterable, Identifiable, Sendable {
    case calendar, reminders, contacts

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .calendar: "Calendar"
        case .reminders: "Reminders"
        case .contacts: "Contacts"
        }
    }

    /// The app itself, so its own icon can be shown as the system draws it.
    public var bundleID: String {
        switch self {
        case .calendar: "com.apple.iCal"
        case .reminders: "com.apple.reminders"
        case .contacts: "com.apple.AddressBook"
        }
    }

    public var symbol: String {
        switch self {
        case .calendar: "calendar"
        case .reminders: "checklist"
        case .contacts: "person.crop.circle"
        }
    }

    public var summary: String {
        switch self {
        case .calendar: "See your events and add new ones."
        case .reminders: "See your reminders and add new ones."
        case .contacts: "Look up people's emails and phone numbers."
        }
    }
}

/// What macOS says about one app.
public enum MacAppAccess: Equatable, Sendable {
    case notAsked, allowed, denied
}

public struct CalendarEvent: Equatable, Sendable {
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var location: String?
    public var calendar: String

    public init(title: String, start: Date, end: Date, isAllDay: Bool = false, location: String? = nil, calendar: String = "") {
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.location = location
        self.calendar = calendar
    }
}

public struct ReminderItem: Equatable, Sendable {
    public var title: String
    public var due: Date?
    public var list: String
    public var isDone: Bool

    public init(title: String, due: Date? = nil, list: String = "", isDone: Bool = false) {
        self.title = title
        self.due = due
        self.list = list
        self.isDone = isDone
    }
}

public struct ContactCard: Equatable, Sendable {
    public var name: String
    public var organization: String
    public var emails: [String]
    public var phones: [String]

    public init(name: String, organization: String = "", emails: [String] = [], phones: [String] = []) {
        self.name = name
        self.organization = organization
        self.emails = emails
        self.phones = phones
    }
}

/// The Mac's calendar, reminders and contacts. Tests pass one that keeps them in memory.
public protocol MacAppsBridge: Sendable {
    func access(_ app: MacApp) -> MacAppAccess
    /// Asks macOS, which shows its own prompt the first time. True when allowed.
    func requestAccess(_ app: MacApp) async -> Bool
    func events(from start: Date, to end: Date) async throws -> [CalendarEvent]
    func addEvent(_ event: CalendarEvent, notes: String?) async throws
    func reminders(includeDone: Bool) async throws -> [ReminderItem]
    func addReminder(_ reminder: ReminderItem) async throws
    func contacts(matching query: String) async throws -> [ContactCard]
}

public enum MacAppsError: Error, LocalizedError, Equatable {
    case noAccess(MacApp)
    case noDefaultList(MacApp)

    public var errorDescription: String? {
        switch self {
        case let .noAccess(app): "Muster is not allowed to use \(app.name). Turn it on in System Settings ▸ Privacy & Security."
        case let .noDefaultList(app): "\(app.name) has no default \(app == .calendar ? "calendar" : "list") to add to."
        }
    }
}

#if os(macOS)
/// The real thing: EventKit for Calendar and Reminders, the Contacts framework for Contacts.
public final class SystemMacApps: MacAppsBridge, @unchecked Sendable {
    private let lock = NSLock()
    /// Created on first use, so merely reading the access status never opens the stores.
    private var _events: EKEventStore?
    private var _people: CNContactStore?

    private var events: EKEventStore {
        lock.withLock {
            if let existing = _events { return existing }
            let created = EKEventStore()
            _events = created
            return created
        }
    }

    private var people: CNContactStore {
        lock.withLock {
            if let existing = _people { return existing }
            let created = CNContactStore()
            _people = created
            return created
        }
    }

    public init() {}

    public func access(_ app: MacApp) -> MacAppAccess {
        switch app {
        case .calendar: Self.access(EKEventStore.authorizationStatus(for: .event))
        case .reminders: Self.access(EKEventStore.authorizationStatus(for: .reminder))
        case .contacts:
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .authorized: .allowed
            case .notDetermined: .notAsked
            default: .denied
            }
        }
    }

    private static func access(_ status: EKAuthorizationStatus) -> MacAppAccess {
        switch status {
        case .fullAccess: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    public func requestAccess(_ app: MacApp) async -> Bool {
        switch app {
        case .calendar: (try? await events.requestFullAccessToEvents()) ?? false
        case .reminders: (try? await events.requestFullAccessToReminders()) ?? false
        case .contacts: (try? await people.requestAccess(for: .contacts)) ?? false
        }
    }

    public func events(from start: Date, to end: Date) async throws -> [CalendarEvent] {
        guard access(.calendar) == .allowed else { throw MacAppsError.noAccess(.calendar) }
        let predicate = events.predicateForEvents(withStart: start, end: end, calendars: nil)
        return events.events(matching: predicate).map { event in
            CalendarEvent(
                title: event.title ?? "", start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
                location: event.location, calendar: event.calendar?.title ?? ""
            )
        }
    }

    public func addEvent(_ event: CalendarEvent, notes: String?) async throws {
        guard access(.calendar) == .allowed else { throw MacAppsError.noAccess(.calendar) }
        guard let calendar = events.defaultCalendarForNewEvents else { throw MacAppsError.noDefaultList(.calendar) }
        let new = EKEvent(eventStore: events)
        new.title = event.title
        new.startDate = event.start
        new.endDate = event.end
        new.isAllDay = event.isAllDay
        new.location = event.location
        new.notes = notes
        new.calendar = calendar
        try events.save(new, span: .thisEvent)
    }

    public func reminders(includeDone: Bool) async throws -> [ReminderItem] {
        guard access(.reminders) == .allowed else { throw MacAppsError.noAccess(.reminders) }
        let predicate = includeDone
            ? events.predicateForReminders(in: nil)
            : events.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let store = events
        return await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { found in
                let items = (found ?? []).map { reminder in
                    ReminderItem(
                        title: reminder.title ?? "",
                        due: reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) },
                        list: reminder.calendar?.title ?? "",
                        isDone: reminder.isCompleted
                    )
                }
                continuation.resume(returning: items)
            }
        }
    }

    public func addReminder(_ reminder: ReminderItem) async throws {
        guard access(.reminders) == .allowed else { throw MacAppsError.noAccess(.reminders) }
        let lists = events.calendars(for: .reminder)
        let named = lists.first { $0.title.compare(reminder.list, options: .caseInsensitive) == .orderedSame }
        guard let list = named ?? events.defaultCalendarForNewReminders() else { throw MacAppsError.noDefaultList(.reminders) }
        let new = EKReminder(eventStore: events)
        new.title = reminder.title
        new.calendar = list
        if let due = reminder.due {
            new.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
        }
        try events.save(new, commit: true)
    }

    public func contacts(matching query: String) async throws -> [ContactCard] {
        guard access(.contacts) == .allowed else { throw MacAppsError.noAccess(.contacts) }
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
        ]
        let found = try people.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: query), keysToFetch: keys)
        return found.prefix(20).map { contact in
            ContactCard(
                name: CNContactFormatter.string(from: contact, style: .fullName) ?? "",
                organization: contact.organizationName,
                emails: contact.emailAddresses.map { $0.value as String },
                phones: contact.phoneNumbers.map { $0.value.stringValue }
            )
        }
    }
}
#endif

/// Dates as models write them, read in the Mac's time zone: "2026-11-04", "2026-11-04T10:00",
/// "2026-11-04T10:00:00", or any of those with a Z or an offset.
public enum MacAppDates {
    public static func parse(_ text: String, timeZone: TimeZone = .current) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let withZone = ISO8601DateFormatter()
        withZone.formatOptions = [.withInternetDateTime]
        if let date = withZone.date(from: trimmed) { return date }
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) { return date }
        }
        return nil
    }

    /// "Wed 4 Nov 10:00", or without the time for all-day things.
    public static func readable(_ date: Date, withTime: Bool = true, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = timeZone
        formatter.dateFormat = withTime ? "EEE d MMM HH:mm" : "EEE d MMM"
        return formatter.string(from: date)
    }
}
