import AppKit
import MusterCore
import SwiftUI

/// The person, and a year of the crew's work with them.
struct ProfileSettings: View {
    @Environment(AppModel.self) private var model
    var now: Date?
    @State private var name = ""
    @State private var about = ""
    /// Counted once per change in the conversations, not on every redraw.
    @State private var history: ActivityHistory?

    private var messageCount: Int {
        model.messageCount
    }

    /// Set on appear, so the numbers arrive in order instead of all at once. Reduce Motion skips it.
    @State private var arrived = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    var body: some View {
        // Same canvas and grouped rows as Mac apps. A system form paints its own background.
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                ProfileForm(name: $name, about: $about)

                if let history {
                    // The five tiles arrive one after another, left to right.
                    HStack(spacing: 10) {
                        StatTile(title: "Messages", value: history.messages.formatted(), detail: "This year")
                            .modifier(Arrival(shown: arrived, delay: 0))
                        StatTile(title: "Active days", value: history.activeDays.formatted(), detail: "This year")
                            .modifier(Arrival(shown: arrived, delay: 0.05))
                        StatTile(title: "Current streak", value: Self.days(history.currentStreak), detail: "Today included")
                            .modifier(Arrival(shown: arrived, delay: 0.1))
                        StatTile(title: "Longest streak", value: Self.days(history.longestStreak), detail: "This year")
                            .modifier(Arrival(shown: arrived, delay: 0.15))
                        StatTile(
                            title: "Busiest day",
                            value: history.busiest.map { $0.count.formatted() } ?? "–",
                            detail: history.busiest.map { ActivitySection.dayFormat.string(from: $0.date) } ?? "Nothing yet"
                        )
                        .modifier(Arrival(shown: arrived, delay: 0.2))
                    }
                    .onAppear { arrived = true }

                    SettingsLabeledGroup("Activity", detail: "\(Self.days(history.activeDays)) with work in the last year") {
                        ActivitySection(history: history)
                            .padding(16)
                    }

                    HStack(alignment: .top, spacing: 14) {
                        SettingsLabeledGroup("Numbers") {
                            SettingsValueRow(title: "Most used brain", value: mostUsedBrain(history))
                            SettingsHairline()
                            SettingsValueRow(title: "Busiest weekday", value: busiestWeekday(history))
                            SettingsHairline()
                            SettingsValueRow(title: "Teammates", value: model.agents.count.formatted())
                            SettingsHairline()
                            SettingsValueRow(title: "Rooms", value: model.rooms.count.formatted())
                        }
                        .frame(maxWidth: .infinity)
                        SettingsLabeledGroup("Most active") {
                            if history.teammates.isEmpty {
                                SettingsValueRow(title: "Nobody yet", value: "")
                            } else {
                                MostActiveRows(history: history)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            name = model.storedUserName ?? ""
            about = model.userAbout
        }
        // A year of messages is counted off the main thread, once per change. The count runs in
        // this view's task, so a newer count (or leaving the page) wins and the older one is
        // dropped instead of landing late.
        .task(id: messageCount) {
            let state = model.state, when = now ?? .now
            let counted = await ActivityHistory.counted(state, now: when)
            guard !Task.isCancelled else { return }
            history = counted
        }
        .task(id: "\(name)\0\(about)") {
            guard name != (model.storedUserName ?? "") || about != model.userAbout else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            model.setUserName(name)
            model.setUserAbout(about)
        }
        .onDisappear {
            model.setUserName(name)
            model.setUserAbout(about)
        }
    }

    /// The brain behind the most replies this year, by its display name.
    private func mostUsedBrain(_ history: ActivityHistory) -> String {
        var replies: [String: Int] = [:]
        for entry in history.teammates {
            guard let agent = model.agent(entry.id) else { continue }
            replies[ModelName.display(agent.model), default: 0] += entry.replies
        }
        guard let top = replies.max(by: { $0.value < $1.value }), history.messages > 0 else { return "Nothing yet" }
        let share = Int((Double(top.value) / Double(max(1, replies.values.reduce(0, +))) * 100).rounded())
        return "\(top.key) · \(share)%"
    }

    private func busiestWeekday(_ history: ActivityHistory) -> String {
        let calendar = Calendar.autoupdatingCurrent
        var counts: [Int: Int] = [:]
        for day in history.days { counts[calendar.component(.weekday, from: day.date), default: 0] += day.count }
        guard let top = counts.max(by: { $0.value < $1.value }), top.value > 0 else { return "Nothing yet" }
        // The interface is in English whatever the Mac's language is.
        var english = calendar
        english.locale = Locale(identifier: "en_GB")
        return english.standaloneWeekdaySymbols[top.key - 1]
    }

    private static func days(_ count: Int) -> String { count == 1 ? "1 day" : "\(count.formatted()) days" }
}

/// One number on the profile, with what it counts above it and its span below.
struct StatTile: View {
    let title: String
    let value: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
            Text(value)
                .font(Theme.statValue)
                .foregroundStyle(Theme.text)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(detail)
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.tertiary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
        .accessibilityElement(children: .combine)
    }
}
