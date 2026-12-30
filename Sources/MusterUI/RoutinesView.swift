import AppKit
import MusterCore
import SwiftUI

/// A teammate's routines: what runs, when, and the switch to pause it.
public struct RoutinesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let agent: Agent
    var now: Date?
    @State private var editing: Routine?

    public init(agent: Agent, now: Date? = nil) {
        self.agent = agent
        self.now = now
    }

    private var routines: [Routine] { model.routines(of: agent.id) }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                AgentAvatar(agent: agent, size: 40, gaze: CGPoint(x: -0.4, y: -0.4))
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(agent.name)'s routines")
                        .font(Theme.title)
                        .foregroundStyle(Theme.text)
                    Text("They run while Muster is open. Ask \(agent.name) in the chat, or add one here.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 14)

            ScrollView {
                VStack(spacing: 8) {
                    if routines.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "clock")
                                .font(Theme.Glyph.emptyRoutines)
                                .foregroundStyle(Theme.tertiary)
                            Text("No routines yet")
                                .font(Theme.body)
                                .foregroundStyle(Theme.secondary)
                            Text("Try “every weekday at 8, summarize today's bookings”.")
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.tertiary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                    }
                    ForEach(routines) { routine in
                        RoutineRow(routine: routine, now: now ?? .now, onEdit: { editing = routine })
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 12)
            }

            HStack {
                Button("New Routine") {
                    editing = Routine(
                        agentID: agent.id, title: "", instructions: "",
                        schedule: .daily(hour: 8, weekdays: Schedule.workdays), nextRun: .now
                    )
                }
                .buttonStyle(SecondaryButtonStyle())
                CalendarFeedButton()
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .onExitCommand { dismiss() }
        // As tall as its routines need, between a short sheet and one that scrolls.
        .frame(width: 520, height: min(560, max(300, 170 + CGFloat(max(routines.count, 1)) * 112)))
        .sheetSurface()
        .environment(\.avatarsStill, true)
        .sheet(item: $editing) { routine in
            RoutineEditor(routine: routine)
        }
    }
}

/// Puts every teammate's routines in Calendar, as a calendar it subscribes to: on first use the
/// feed starts and Calendar opens to subscribe. Daily routines and wake-ups show; repeats every
/// few minutes or hours stay here.
private struct CalendarFeedButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.calendarFeedOn {
                Menu {
                    Button("Subscribe in Calendar") { open() }
                        .disabled(model.calendarFeedURL == nil)
                    Button("Copy Address") {
                        Pasteboard.copy(model.calendarFeedURL?.absoluteString ?? "")
                    }
                    .disabled(model.calendarFeedURL == nil)
                    Divider()
                    Button("Stop Showing in Calendar") { Task { await model.setCalendarFeed(false) } }
                } label: {
                    HStack(spacing: 5) {
                        Text("In Calendar")
                        Image(systemName: "chevron.down").font(Theme.Glyph.chevron)
                    }
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .fixedSize()
            } else {
                Button("Show in Calendar") {
                    Task {
                        await model.setCalendarFeed(true)
                        open()
                    }
                }
            }
        }
        .buttonStyle(SecondaryButtonStyle())
        .help(model.calendarFeedProblem
              ?? "Every teammate's daily routines and wake-ups, as a calendar Calendar reads while Muster is open. Repeats every few minutes or hours stay here.")
    }

    private func open() {
        if let url = model.calendarFeedURL { NSWorkspace.shared.open(url) }
    }
}

struct RoutineSwitch: View {
    @Environment(AppModel.self) private var model
    let routine: Routine

    var body: some View {
        let action = routine.enabled ? "Pause \(routine.title)" : "Resume \(routine.title)"
        Toggle(action, isOn: Binding(
            get: { routine.enabled },
            set: { model.setRoutineEnabled($0, for: routine.id) }
        ))
        .toggleStyle(.switch)
        .controlSize(.mini)
        .labelsHidden()
        .fixedSize()
        .clickable()
        .help(action)
        .accessibilityLabel(action)
    }
}

private struct RoutineRow: View {
    @Environment(AppModel.self) private var model
    let routine: Routine
    let now: Date
    let onEdit: () -> Void
    @State private var hovering = false

    private var when: String {
        var parts = [routine.schedule.summary]
        if routine.aloud { parts.append("read aloud") }
        if routine.lastRunQuiet { parts.append("Last run quiet") }
        if routine.enabled {
            parts.append("Next: \(TimeLabels().upcoming(routine.nextRun, now: now))")
        } else {
            parts.append("Paused")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(routine.title)
                        .font(Theme.routineTitle)
                        .foregroundStyle(routine.enabled ? Theme.text : Theme.secondary)
                    if routine.dryRun {
                        Text("Dry run")
                            .font(Theme.tag)
                            .foregroundStyle(Theme.tint(.amber))
                            .padding(.horizontal, 6)
                            .frame(height: 17)
                            .background(Theme.tint(.amber).opacity(0.14), in: Capsule())
                    }
                }
                Text(routine.instructions)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "clock").font(Theme.Glyph.meta)
                    Text(when)
                        .lineLimit(2)
                }
                .font(Theme.meta)
                .foregroundStyle(Theme.tertiary)
                .padding(.top, 2)
                if routine.dryRun {
                    HStack(spacing: 8) {
                        Text("Only says what it would do until you trust it.")
                            .font(Theme.smallDetail)
                            .foregroundStyle(Theme.secondary)
                        Button("Let it act") {
                            model.promoteRoutineFromDryRun(routine.id)
                        }
                        .buttonStyle(.pill)
                    }
                    .padding(.top, 4)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                RoutineSwitch(routine: routine)

                // Laid out always, shown on hover, so the row never jumps.
                HStack(spacing: 2) {
                    SmallButton(symbol: "play", help: "Run now") { model.runRoutineNow(routine.id) }
                        .disabled(model.isStreaming(routine.agentID))
                    SmallButton(symbol: "pencil", help: "Edit", action: onEdit)
                    SmallButton(symbol: "trash", help: "Delete") { Removal.routine(routine, from: model).ask() }
                }
                .opacity(hovering ? 1 : 0)
            }
        }
        .padding(14)
        .background(Theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
    }
}

private struct SmallButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Theme.Glyph.smallButton)
                .foregroundStyle(Theme.secondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Create or change a routine: what to do, and daily at a time or every few hours.
public struct RoutineEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var routine: Routine
    @State private var time: Date

    public init(routine: Routine) {
        _routine = State(initialValue: routine)
        _time = State(initialValue: Calendar.autoupdatingCurrent.date(
            bySettingHour: routine.schedule.hour, minute: routine.schedule.minute, second: 0, of: .now
        ) ?? .now)
    }

    private var isNew: Bool { model.routine(routine.id) == nil }

    public var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Title", text: $routine.title, prompt: Text("Morning brief"))
                    TextField("What to do", text: $routine.instructions, prompt: Text("Summarize today's bookings and anything that needs me."), axis: .vertical)
                        .lineLimit(3...6)
                }
                Section("When") {
                    if routine.schedule.kind == .once {
                        // A teammate's own wake-up: it runs once, at the time it chose.
                        LabeledContent("Once", value: routine.nextRun.formatted(date: .abbreviated, time: .shortened))
                    } else {
                        Picker("Repeat", selection: $routine.schedule.kind) {
                            Text("Daily").tag(Schedule.Kind.daily)
                            Text("Every so often").tag(Schedule.Kind.interval)
                        }
                        .pickerStyle(.segmented)
                    }
                    if routine.schedule.kind == .daily {
                        DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                        LabeledContent("Days") { WeekdayPicker(days: $routine.schedule.weekdays) }
                    } else if routine.schedule.kind == .interval {
                        Stepper {
                            Text(routine.schedule.summary)
                        } onIncrement: {
                            step(by: 1)
                        } onDecrement: {
                            step(by: -1)
                        }
                    }
                }
                if !isNew {
                    Section {
                        Toggle("Webhook", isOn: Binding(
                            get: { routine.webhookID != nil },
                            set: { on in
                                Task { @MainActor in
                                    await model.setRoutineWebhook(on, for: routine.id)
                                    // Only the webhook: the rest of the form may hold edits not saved yet.
                                    routine.webhookID = model.routine(routine.id)?.webhookID
                                }
                            }
                        ))
                        if routine.webhookID != nil,
                           let url = model.routineWebhookURL(for: routine.id) {
                            HStack(spacing: 8) {
                                Text(url.absoluteString)
                                    .font(Theme.meta)
                                    .foregroundStyle(Theme.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                Spacer(minLength: 4)
                                Button("Copy") { Pasteboard.copy(url.absoluteString) }
                            }
                        }
                        if let problem = model.webhookProblem {
                            Text(problem)
                                .font(Theme.smallDetail)
                                .foregroundStyle(Theme.tint(.amber))
                        }
                    } footer: {
                        Text("While Muster is open, a POST to this local address runs the routine now, with the request body as context. Only this Mac can reach it.")
                            .formFooter()
                    }
                }
                Section {
                    Toggle("Read it aloud", isOn: $routine.aloud)
                    if routine.schedule.kind != .once {
                        Toggle("Dry run (rehearsal only)", isOn: $routine.dryRun)
                    }
                } footer: {
                    Text("Read aloud speaks short replies. Dry run restricts the routine to read-only tools so it reports what it would do without changing anything.")
                        .formFooter()
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            HStack {
                Text(scheduled.summary)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") {
                    if isNew {
                        model.addRoutine(
                            for: routine.agentID, title: routine.title, instructions: routine.instructions,
                            schedule: scheduled, aloud: routine.aloud,
                            dryRun: routine.dryRun || Routine.looksLikeItActs(routine.instructions)
                        )
                    } else {
                        var updated = routine
                        updated.schedule = scheduled
                        model.updateRoutine(updated)
                    }
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(routine.title.trimmingCharacters(in: .whitespaces).isEmpty
                    || routine.instructions.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 460, height: 560)
        .sheetSurface()
    }

    /// The schedule with the picked time folded in.
    private var scheduled: Schedule {
        var schedule = routine.schedule
        let parts = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: time)
        schedule.hour = parts.hour ?? 8
        schedule.minute = parts.minute ?? 0
        return schedule
    }

    /// The repeats offered, in minutes: short ones for watching something, then whole hours.
    private static let steps = [5, 10, 15, 20, 30, 45] + (1...24).map { $0 * 60 }

    private func step(by offset: Int) {
        let steps = Self.steps
        let current = steps.firstIndex { $0 >= routine.schedule.intervalMinutes } ?? steps.count - 1
        routine.schedule.intervalMinutes = steps[min(max(current + offset, 0), steps.count - 1)]
    }
}

/// Seven round toggles, Monday first. None selected means every day.
private struct WeekdayPicker: View {
    @Binding var days: Set<Int>
    private let order = [2, 3, 4, 5, 6, 7, 1]
    private let letters = ["M", "T", "W", "T", "F", "S", "S"]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(order.enumerated()), id: \.element) { index, day in
                let on = days.isEmpty || days.contains(day)
                Button {
                    var next = days.isEmpty ? Set(order) : days
                    if next.contains(day) { next.remove(day) } else { next.insert(day) }
                    days = next.count == 7 || next.isEmpty ? [] : next
                } label: {
                    Text(letters[index])
                        .font(Theme.chip)
                        .foregroundStyle(on ? Theme.userText : Theme.secondary)
                        .frame(width: 24, height: 24)
                        .background(on ? Theme.userBubble : Theme.raised, in: Circle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(Calendar.autoupdatingCurrent.weekdaySymbols[day - 1])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// In the chat: a run started by a routine, not by the person typing.
struct RoutineMarker: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let routine: Routine?

    private var isWakeUp: Bool {
        routine?.schedule.kind == .once
            || (routine == nil && message.routineDryRun != true && (message.routineTitle?.hasPrefix("Back") ?? false))
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isWakeUp ? "arrow.uturn.backward" : "clock")
                .font(Theme.Glyph.notice)
            // A one-off wake-up is gone by now: the message keeps its title.
            Text(isWakeUp
                 ? (message.routineTitle ?? "Back")
                 : "\(message.routineTitle ?? routine?.title ?? "Routine") · \(message.routineDryRun == true ? "dry run" : "routine")")
                .font(Theme.notice)
                .foregroundStyle(message.routineDryRun == true ? Theme.tint(.amber) : Theme.secondary)
            Text(message.content)
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.tertiary)
                .lineLimit(1)
            if message.routineDryRun == true, let routine, routine.dryRun {
                Button("Let it act") {
                    model.promoteRoutineFromDryRun(routine.id)
                }
                .buttonStyle(.pill)
            }
        }
        .foregroundStyle(Theme.secondary)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Theme.raised, in: Capsule())
        .frame(maxWidth: .infinity)
        .help(message.content)
    }
}
