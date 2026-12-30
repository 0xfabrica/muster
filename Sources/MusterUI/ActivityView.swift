import AppKit
import MusterCore
import SwiftUI

/// A year of the crew's work in the profile: four numbers, a grid of days, and who did the most.
struct ActivitySection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let history: ActivityHistory
    @State private var hovered: ActivityHistory.Day?
    /// How much of the year is drawn: it sweeps in from the oldest week once, on appear.
    @State private var revealed: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0

    private static let cell: CGFloat = 9
    private static let gap: CGFloat = 3
    /// The grid's squares grow to fill the width it is given.
    @State private var width: CGFloat = 0

    private var step: CGFloat {
        let count = CGFloat(max(weeks.count, 1))
        // Fill the card, but never grow into huge squares on a wide window.
        let fit = width > 0 ? width / count : Self.cell + Self.gap
        return min(Self.cell + Self.gap + 4, max(8, fit))
    }

    private var side: CGFloat { max(6, step - Self.gap) }

    private func week(_ index: Int) -> [ActivityHistory.Day] { weeks[index] }

    /// The year cut into columns of seven, once.
    private let weeks: [[ActivityHistory.Day]]

    init(history: ActivityHistory) {
        self.history = history
        weeks = stride(from: 0, to: history.days.count, by: 7).map { Array(history.days[$0..<min($0 + 7, history.days.count)]) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
                // One line that names the hovered day; it is always there, so nothing moves.
                Text(hovered.map { "\(Self.longFormat.string(from: $0.date)) · \(messages($0.count))" }
                     ?? "\(messages(history.messages)) this year")
                    .font(Theme.rowDetail)
                    .foregroundStyle(hovered == nil ? Theme.secondary : Theme.text)
                    .monospacedDigit()
                    .frame(height: 16, alignment: .leading)
                    .animation(nil, value: hovered)

                months
                // One drawing for the whole year and one hover for all of it: a year is ~370
                // squares, and a view each made the profile slow to move the pointer over.
                Canvas { context, _ in
                    for (column, week) in weeks.enumerated() {
                        for (row, day) in week.enumerated() {
                            let rect = CGRect(x: CGFloat(column) * step, y: CGFloat(row) * step, width: side, height: side)
                            let shape = Path(roundedRect: rect, cornerRadius: 2.5, style: .continuous)
                            context.fill(shape, with: .color(Self.color(day.level)))
                            if day == hovered {
                                context.stroke(shape.strokedPath(StrokeStyle(lineWidth: 1)), with: .color(Theme.text.opacity(0.8)))
                            }
                        }
                    }
                }
                .frame(height: 7 * step - (step - side))
                .frame(maxWidth: .infinity)
                .mask(alignment: .leading) {
                    GeometryReader { proxy in
                        Rectangle().frame(width: proxy.size.width * revealed)
                    }
                }
                .onAppear {
                    if reduceMotion {
                        revealed = 1
                    } else {
                        withAnimation(.easeOut(duration: 0.9).delay(0.15)) { revealed = 1 }
                    }
                }
                .background(GeometryReader { proxy in
                    Color.clear.onAppear { width = proxy.size.width + Self.gap }
                        .onChange(of: proxy.size.width) { width = $1 + Self.gap }
                })
                .onContinuousHover { phase in
                    let day: ActivityHistory.Day?
                    if case let .active(point) = phase {
                        let column = Int(point.x / step), row = Int(point.y / step)
                        day = weeks.indices.contains(column) && week(column).indices.contains(row) ? week(column)[row] : nil
                    } else {
                        day = nil
                    }
                    // The pointer moves across one square for many events; redraw only when the day changes.
                    if day != hovered { hovered = day }
                }
                .accessibilityElement()
                .accessibilityLabel("A year of activity, \(history.activeDays) active days")
                HStack(spacing: 4) {
                    Spacer()
                    Text("Less").font(Theme.meta).foregroundStyle(Theme.tertiary)
                    ForEach(0..<5) { level in
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(Self.color(level))
                            .frame(width: Self.cell, height: Self.cell)
                    }
                    Text("More").font(Theme.meta).foregroundStyle(Theme.tertiary)
                }
        }
    }

    /// Month names over the week they begin in.
    private var months: some View {
        let calendar = Calendar.autoupdatingCurrent
        return ZStack(alignment: .topLeading) {
            ForEach(Array(weeks.enumerated()), id: \.offset) { index, week in
                if let first = week.first, index == 0 || calendar.component(.month, from: first.date)
                    != calendar.component(.month, from: weeks[index - 1].first!.date), index < weeks.count - 2 {
                    Text(Self.monthFormat.string(from: first.date))
                        .font(Theme.meta)
                        .foregroundStyle(Theme.tertiary)
                        .fixedSize()
                        .offset(x: CGFloat(index) * step)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 14)
    }

    /// The crew's own green, from faint to full; a day without work is a quiet square.
    static func color(_ level: Int) -> Color {
        switch level {
        case 0: Theme.hairlineStrong
        case 1: Theme.tint(.sage).opacity(0.2)
        case 2: Theme.tint(.sage).opacity(0.42)
        case 3: Theme.tint(.sage).opacity(0.68)
        default: Theme.tint(.sage)
        }
    }

    private func messages(_ count: Int) -> String { count == 1 ? "1 message" : "\(count.formatted()) messages" }

    static let dayFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_GB")
        format.setLocalizedDateFormatFromTemplate("d MMM")
        return format
    }()

    static let longFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_GB")
        format.setLocalizedDateFormatFromTemplate("EEE d MMM yyyy")
        return format
    }()

    static let monthFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_GB")
        format.setLocalizedDateFormatFromTemplate("MMM")
        return format
    }()
}

/// Who answered most, as rows in a settings group.
struct MostActiveRows: View {
    @Environment(AppModel.self) private var model
    let history: ActivityHistory

    var body: some View {
        let shown = Array(history.teammates.prefix(3))
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, entry in
                if let agent = model.agent(entry.id) {
                    HStack(spacing: 10) {
                        AgentAvatar(agent: agent, size: 22)
                        Text(agent.name)
                            .font(Theme.rowTitle)
                            .foregroundStyle(Theme.text)
                        Spacer(minLength: 8)
                        Text(entry.replies == 1 ? "1 reply" : "\(entry.replies.formatted()) replies")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .gazeBlock()
                    if index < shown.count - 1 {
                        SettingsHairline()
                    }
                }
            }
        }
    }
}
