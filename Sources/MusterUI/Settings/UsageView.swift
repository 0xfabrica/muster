import Charts
import MusterCore
import SwiftUI

/// Settings ▸ Usage: every token, where it went. Counts are the providers' own; the split of
/// what was sent is measured on what Muster sent, scaled to their count.
struct UsageSettings: View {
    @Environment(AppModel.self) private var model
    /// For snapshots; the real clock otherwise.
    var now: Date?
    @State private var period: Period = .week

    enum Period: String, CaseIterable, Identifiable {
        case today, week, month
        var id: String { rawValue }
        var title: String {
            switch self {
            case .today: "Today"
            case .week: "7 days"
            case .month: "30 days"
            }
        }
        var days: Int {
            switch self {
            case .today: 0
            case .week: 6
            case .month: 29
            }
        }
    }

    private var since: Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now ?? .now)
        return calendar.date(byAdding: .day, value: -period.days, to: today) ?? today
    }

    var body: some View {
        let entries = model.usage.entries(since: since)
        let total = model.usage.total(since: since)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    Text("Every answer's tokens, as each provider counted them.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                    Spacer()
                    Picker("Period", selection: $period) {
                        ForEach(Period.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }

                PlansAndBalances()

                if entries.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "chart.bar")
                            .font(Theme.Glyph.emptyUsage)
                            .foregroundStyle(Theme.tertiary)
                        Text("Nothing counted yet")
                            .font(Theme.settingTitle)
                            .foregroundStyle(Theme.text)
                        Text("Counts start with the next answer from a brain that reports them.")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                } else {
                    HStack(spacing: 10) {
                        StatTile(title: "Tokens", value: Self.short(total.usage.total), detail: "\(total.requests) answers")
                        StatTile(title: "Sent", value: Self.short(total.usage.input), detail: "\(Self.percent(total.usage.cached, of: total.usage.input)) from cache")
                        StatTile(title: "Written", value: Self.short(total.usage.output),
                                 detail: total.usage.reasoning > 0 ? "\(Self.short(total.usage.reasoning)) reasoning" : "No reasoning")
                        StatTile(title: "Per answer", value: Self.short(total.requests == 0 ? 0 : total.usage.total / total.requests), detail: "on average")
                    }

                    if period != .today {
                        SettingsLabeledGroup("By day", detail: "Cached tokens are what the provider already had; most bill them far lower.") {
                            DailyChart(entries: entries, since: since, days: period.days + 1)
                                .padding(16)
                        }
                    }

                    SettingsLabeledGroup("Where the sent tokens go", detail: "What each request carried. Cached tokens are billed far lower by most providers.") {
                        VStack(alignment: .leading, spacing: 14) {
                            MakeupBar(makeup: total.makeup)
                            if let tip = Self.tip(for: total) {
                                Label(tip, systemImage: "lightbulb")
                                    .font(Theme.rowDetail)
                                    .foregroundStyle(Theme.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(16)
                    }

                    SettingsLabeledGroup("By teammate") {
                        breakdown(Dictionary(grouping: entries, by: \.agentID).compactMap { id, rows in
                            model.agent(id).map { agent in
                                Row(id: id.uuidString, total: rows.reduce(0) { $0 + $1.usage.total },
                                    detail: "\(rows.reduce(0) { $0 + $1.requests }) answers", color: Theme.tint(agent.tint),
                                    label: TeammateLabel(agent: agent))
                            }
                        }, tint: Theme.tint(.sage))
                    }

                    SettingsLabeledGroup("By brain") {
                        breakdown(Dictionary(grouping: entries, by: { "\($0.providerID.uuidString)|\($0.model)" }).map { key, rows in
                            let provider = rows.first.flatMap { model.provider($0.providerID) }
                            let modelName = rows.first?.model ?? ""
                            return Row(id: key, total: rows.reduce(0) { $0 + $1.usage.total },
                                       detail: "\(Self.percent(rows.reduce(0) { $0 + $1.usage.cached }, of: rows.reduce(0) { $0 + $1.usage.input })) cached",
                                       label: BrainLabel(provider: provider, modelName: modelName))
                        }, tint: Theme.tint(.sky))
                    }

                    SettingsLabeledGroup("By kind of work") {
                        breakdown(Dictionary(grouping: entries, by: \.kind).map { kind, rows in
                            Row(id: kind.rawValue, total: rows.reduce(0) { $0 + $1.usage.total },
                                detail: "\(rows.reduce(0) { $0 + $1.requests }) answers",
                                label: Text(kind.title).foregroundStyle(Theme.text))
                        }, tint: Theme.tint(.amber))
                    }

                    Text("Claude Code and OpenCode run on your own plan and report its window in Brains instead. Muster keeps these counts for 90 days and never what was said.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
        }
        .animation(Theme.settle, value: period)
    }

    /// One line of a breakdown; every row of one breakdown has the same kind of label.
    private struct Row<Label: View>: Identifiable {
        let id: String
        let total: Int
        let detail: String
        var color: Color?
        let label: Label
    }

    private struct TeammateLabel: View {
        let agent: Agent
        var body: some View {
            HStack(spacing: 8) {
                AgentAvatar(agent: agent, size: 20)
                Text(agent.name).foregroundStyle(Theme.text)
            }
        }
    }

    private struct BrainLabel: View {
        let provider: ProviderConfig?
        let modelName: String
        var body: some View {
            HStack(spacing: 8) {
                if let brand = provider?.brand, let mark = BrandImages.menuImage(for: brand, side: 14) {
                    Image(nsImage: mark).renderingMode(mark.isTemplate ? .template : .original)
                        .foregroundStyle(Theme.text)
                        .frame(width: 20)
                }
                Text(ModelName.display(modelName)).foregroundStyle(Theme.text)
                Text(provider?.name ?? "").foregroundStyle(Theme.tertiary)
            }
        }
    }

    /// Rows largest first, each with a bar against the largest.
    private func breakdown<Label: View>(_ rows: [Row<Label>], tint: Color) -> some View {
        let sorted = rows.sorted { $0.total > $1.total }
        let top = max(sorted.first?.total ?? 1, 1)
        return ForEach(Array(sorted.enumerated()), id: \.element.id) { index, row in
            if index > 0 { SettingsHairline() }
            HStack(spacing: 12) {
                row.label
                    .font(Theme.rowTitle)
                    .lineLimit(1)
                    .frame(width: 220, alignment: .leading)
                GeometryReader { proxy in
                    Capsule().fill((row.color ?? tint).opacity(0.75))
                        .frame(width: max(4, proxy.size.width * CGFloat(row.total) / CGFloat(top)), height: 6)
                        .frame(maxHeight: .infinity)
                }
                .frame(height: 14)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Self.short(row.total)).font(Theme.rowTitle).monospacedDigit().foregroundStyle(Theme.text)
                    Text(row.detail).font(Theme.meta).foregroundStyle(Theme.tertiary)
                }
                .frame(width: 90, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
        }
    }

    /// The one thing worth changing, read off where the tokens went; nil when nothing stands out.
    static func tip(for total: UsageLedger.Summary) -> String? {
        let sent = max(total.usage.input, 1)
        func share(_ part: Int) -> Double { Double(part) / Double(sent) }
        if share(total.makeup.toolResults) > 0.4 {
            return "Most of what is sent is what tools read back. Asking for a part of a file or a page, not all of it, keeps later answers lighter."
        }
        if share(total.makeup.tools) > 0.3 {
            return "Tools are offered with every answer. Switching off connectors and skills a teammate does not use makes each answer lighter."
        }
        if share(total.makeup.conversation) > 0.5 {
            return "Long conversations are sent again with each answer. Clearing a finished one (its ⋯ menu) starts the next lighter; memory keeps what matters."
        }
        if total.usage.input > 20_000, share(total.usage.cached) < 0.2 {
            return "Little was served from cache. Brains that cache what repeats (DeepSeek, OpenAI, Gemini) bill that part far lower."
        }
        return nil
    }

    /// 1,234 → "1.2k", 3,400,000 → "3.4M".
    static func short(_ value: Int) -> String {
        switch value {
        case 1_000_000...: String(format: "%.1fM", Double(value) / 1_000_000)
        case 10_000...: String(format: "%.0fk", Double(value) / 1_000)
        case 1_000...: String(format: "%.1fk", Double(value) / 1_000)
        default: "\(value)"
        }
    }

    static func percent(_ part: Int, of whole: Int) -> String {
        whole == 0 ? "0%" : "\(Int((Double(part) / Double(whole) * 100).rounded()))%"
    }
}

/// The sent tokens as one bar split four ways, with a legend.
private struct MakeupBar: View {
    let makeup: PromptMakeup

    private var parts: [(title: String, detail: String, value: Int, color: Color)] {
        [
            ("Instructions", "Who it is, its memory, the crew", makeup.instructions, Theme.tint(.sage)),
            ("Tools", "What it can do, offered each time", makeup.tools, Theme.tint(.sky)),
            ("Conversation", "What you and it said", makeup.conversation, Theme.tint(.amber)),
            ("Tool results", "Files, pages and apps it read", makeup.toolResults, Theme.tint(.iris)),
        ]
    }

    var body: some View {
        let total = max(parts.reduce(0) { $0 + $1.value }, 1)
        VStack(alignment: .leading, spacing: 14) {
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.title) { part in
                        if part.value > 0 {
                            Rectangle().fill(part.color)
                                .frame(width: max(3, (proxy.size.width - 6) * CGFloat(part.value) / CGFloat(total)))
                        }
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)

            HStack(alignment: .top, spacing: 16) {
                ForEach(parts, id: \.title) { part in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Circle().fill(part.color).frame(width: 8, height: 8)
                            Text(part.title).font(Theme.rowTitle).foregroundStyle(Theme.text)
                        }
                        Text("\(UsageSettings.short(part.value)) · \(UsageSettings.percent(part.value, of: total))")
                            .font(Theme.rowDetail).monospacedDigit().foregroundStyle(Theme.secondary)
                        Text(part.detail).font(Theme.meta).foregroundStyle(Theme.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// Tokens per day, each bar split into what was sent fresh, what the provider served from its
/// cache, and what the brain wrote.
private struct DailyChart: View {
    let entries: [UsageEntry]
    let since: Date
    let days: Int

    private struct Point: Identifiable {
        let day: Date
        let part: String
        let tokens: Int
        var id: String { "\(day.timeIntervalSince1970)-\(part)" }
    }

    private var points: [Point] {
        let calendar = Calendar.current
        return (0..<days).flatMap { offset -> [Point] in
            guard let day = calendar.date(byAdding: .day, value: offset, to: since) else { return [] }
            let today = entries.filter { calendar.isDate($0.day, inSameDayAs: day) }
            let input = today.reduce(0) { $0 + $1.usage.input }
            let cached = today.reduce(0) { $0 + $1.usage.cached }
            let output = today.reduce(0) { $0 + $1.usage.output }
            return [
                Point(day: day, part: "Sent", tokens: input - cached),
                Point(day: day, part: "From cache", tokens: cached),
                Point(day: day, part: "Written", tokens: output),
            ]
        }
    }

    var body: some View {
        Chart(points) { point in
            BarMark(x: .value("Day", point.day, unit: .day), y: .value("Tokens", point.tokens))
                .foregroundStyle(by: .value("Part", point.part))
                .clipShape(.rect(cornerRadius: 3))
        }
        .chartForegroundStyleScale([
            "Sent": Theme.tint(.sky),
            "From cache": Theme.tint(.sky).opacity(0.35),
            "Written": Theme.tint(.amber),
        ])
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine().foregroundStyle(Theme.hairline)
                AxisValueLabel { if let tokens = value.as(Int.self) { Text(UsageSettings.short(tokens)) } }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: days > 10 ? 5 : 1)) { _ in
                AxisValueLabel(format: .dateTime.day().month(.abbreviated))
            }
        }
        .chartLegend(position: .top, alignment: .leading)
        .frame(height: 170)
    }
}

/// What is left to spend, beside what was spent: each plan's window as its brain last reported it,
/// and each account's balance where the provider publishes one (ADR 0043).
private struct PlansAndBalances: View {
    @Environment(AppModel.self) private var model
    @Environment(\.flatSurfaces) private var flatSurfaces
    @State private var checking = false
    @State private var installedLocalBrains: [LocalBrain] = []

    var body: some View {
        let plans = model.providers.filter { model.planUsage[$0.id] != nil }
        let accounts = model.providers.filter { model.balances[$0.id] != nil }
        let detected = installedLocalBrains.isEmpty && flatSurfaces
            ? [LocalBrain.claudeCode, .codex].filter { $0.isEnabledInBuild && LocalBrainLocator().executable(for: $0) != nil }
            : installedLocalBrains
        let waiting = detected.filter { model.planUsage[$0.providerID] == nil }
        SettingsLabeledGroup("Plans and balances", detail: "Plans as their last answer reported them; balances as each provider reports them.") {
            VStack(spacing: 0) {
                ForEach(Array(plans.enumerated()), id: \.element.id) { index, provider in
                    if index > 0 { SettingsHairline() }
                    if let usage = model.planUsage[provider.id] {
                        VStack(alignment: .leading, spacing: 2) {
                            row(provider) {
                                Text("as of \(usage.seenAt.formatted(date: .omitted, time: .shortened))")
                                    .font(Theme.meta)
                                    .foregroundStyle(Theme.tertiary)
                            }
                            PlanWindow(title: "5 hours", used: usage.used, resetsAt: usage.resetsAt)
                            if let weekly = usage.weekly {
                                PlanWindow(title: "Weekly", used: weekly, resetsAt: usage.weeklyResetsAt)
                            }
                        }
                        .padding(.bottom, 10)
                    }
                }
                ForEach(Array(accounts.enumerated()), id: \.element.id) { index, provider in
                    if !plans.isEmpty || index > 0 { SettingsHairline() }
                    if let balance = model.balances[provider.id] {
                        row(provider) {
                            Text(balance.line)
                                .font(Theme.rowDetail.monospacedDigit())
                                .foregroundStyle(Theme.secondary)
                                .help("Checked at \(balance.seenAt.formatted(date: .omitted, time: .shortened))")
                        }
                    }
                }
                // Brains on this Mac with a plan, not heard from yet: say when their figures come.
                ForEach(Array(waiting.enumerated()), id: \.element) { index, brain in
                    if !plans.isEmpty || !accounts.isEmpty || index > 0 { SettingsHairline() }
                    if let provider = model.provider(brain.providerID) {
                        row(provider) {
                            Text("Shows after a teammate answers through it")
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.tertiary)
                        }
                    }
                }
                if plans.isEmpty && accounts.isEmpty && waiting.isEmpty {
                    #if MUSTER_PERSONAL_CLI_BRAINS
                    let emptyCopy = "Claude Code and ChatGPT plans show their limits after their next answer. DeepSeek, OpenRouter and Kimi show what is left once their key is saved."
                    #else
                    let emptyCopy = "ChatGPT plans show their limits after their next answer. DeepSeek, OpenRouter and Kimi show what is left once their key is saved."
                    #endif
                    Text(emptyCopy)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                Task {
                    checking = true
                    await model.refreshBalances()
                    checking = false
                }
            } label: {
                if checking { ProgressView().controlSize(.mini) } else { Text("Check again") }
            }
            .buttonStyle(.pill)
            .disabled(checking)
        }
        .task {
            let found = await Task.detached(priority: .utility) {
                [LocalBrain.claudeCode, .codex].filter { $0.isEnabledInBuild && LocalBrainLocator().executable(for: $0) != nil }
            }.value
            if !Task.isCancelled { installedLocalBrains = found }
            await model.refreshBalances()
        }
    }

    private func row<Value: View>(_ provider: ProviderConfig, @ViewBuilder value: () -> Value) -> some View {
        HStack(spacing: 10) {
            if let brand = provider.brand, let mark = BrandImages.menuImage(for: brand, side: 16) {
                Image(nsImage: mark).renderingMode(mark.isTemplate ? .template : .original)
                    .frame(width: 18)
            }
            Text(provider.name)
                .font(Theme.rowTitle)
                .foregroundStyle(Theme.text)
            Spacer(minLength: 12)
            value()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 40)
    }
}

/// One window of a plan: how much of it is used, as a bar and a share, and how long until it resets.
private struct PlanWindow: View {
    let title: String
    let used: Double
    let resetsAt: Date?

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .frame(width: 64, alignment: .leading)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.hairlineStrong)
                    Capsule()
                        .fill(used >= 0.85 ? Theme.tint(.amber) : Theme.text.opacity(0.85))
                        .frame(width: proxy.size.width * min(1, max(0, used)))
                }
            }
            .frame(height: 5)
            Text("\(Int((used * 100).rounded()))%")
                .font(Theme.rowTitle.monospacedDigit())
                .foregroundStyle(Theme.text)
                .frame(width: 48, alignment: .trailing)
            Text(resetsAt.map(Self.left) ?? "")
                .font(Theme.rowDetail.monospacedDigit())
                .foregroundStyle(Theme.tertiary)
                .frame(width: 72, alignment: .trailing)
        }
        .padding(.leading, 44)
        .padding(.trailing, 16)
        .frame(height: 26)
        .help(resetsAt.map { "Resets \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
    }

    /// Time until the reset, in its two largest units: "2 h 39 min", "3 d 23 h".
    static func left(until date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSinceNow))
        let days = seconds / 86_400, hours = seconds % 86_400 / 3_600, minutes = seconds % 3_600 / 60
        if days > 0 { return "\(days) d \(hours) h" }
        if hours > 0 { return "\(hours) h \(minutes) min" }
        return "\(minutes) min"
    }
}
