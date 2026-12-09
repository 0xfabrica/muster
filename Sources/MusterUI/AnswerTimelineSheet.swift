import MusterCore
import SwiftUI

/// One answer on a time axis: each brain call, tool and handoff as a bar, the slowest marked, and
/// what the brains counted. For seeing why an answer took long (ADR 0046).
public struct AnswerTimelineSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    /// Snapshots pass a fixed moment.
    var now: Date?

    public init(id: UUID, now: Date? = nil) {
        self.id = id
        self.now = now
    }

    public var body: some View {
        Group {
            if let timeline = model.timelines.timeline(id) {
                if timeline.end == nil, now == nil {
                    // Still answering: the bars grow as it works.
                    TimelineView(.periodic(from: .now, by: 0.5)) { context in
                        content(timeline, now: context.date)
                    }
                } else {
                    content(timeline, now: now ?? timeline.end ?? .now)
                }
            } else {
                VStack(spacing: 14) {
                    Text("This answer's timeline is gone. Muster keeps the latest \(TimelineLog.kept) answers since it opened.")
                        .font(Theme.body)
                        .foregroundStyle(Theme.secondary)
                    Button("Done") { dismiss() }.buttonStyle(PrimaryButtonStyle())
                }
                .padding(30)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 680, height: 540)
        .sheetSurface()
        .environment(\.avatarsStill, true)
    }

    private func content(_ timeline: AnswerTimeline, now: Date) -> some View {
        let total = max(timeline.duration(now: now), 0.001)
        let slowest = timeline.slowest(now: now)
        return VStack(spacing: 0) {
            header(timeline, now: now)
            summary(timeline, now: now)
                .padding(.horizontal, 22)
                .padding(.bottom, 16)
            Divider().overlay(Theme.hairline)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Axis(total: total)
                        .padding(.leading, Theme.timelineLabel)
                        .padding(.bottom, 6)
                    ForEach(timeline.spans) { span in
                        Row(span: span, timeline: timeline, total: total, now: now, slowest: span.id == slowest?.id)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
            }
            HStack {
                Legend()
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
    }

    private func header(_ timeline: AnswerTimeline, now: Date) -> some View {
        HStack(spacing: 12) {
            if let agent = model.agent(timeline.agentID) {
                AgentAvatar(agent: agent, size: 40, gaze: CGPoint(x: 0.4, y: -0.3))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("How this answer went")
                    .font(Theme.title)
                    .foregroundStyle(Theme.text)
                Text(subtitle(timeline, now: now))
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
            }
            Spacer()
            ChromeButton(symbol: "xmark", help: "Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 14)
    }

    private func subtitle(_ timeline: AnswerTimeline, now: Date) -> String {
        let started = timeline.start.formatted(date: .omitted, time: .shortened)
        let state = timeline.end == nil ? "working for \(Self.seconds(timeline.duration(now: now)))"
            : "\(Self.seconds(timeline.duration(now: now))) in all"
        return "Started \(started), \(state)"
    }

    private func summary(_ timeline: AnswerTimeline, now: Date) -> some View {
        let brains = timeline.spans.filter { $0.kind == .brain }
        let tools = timeline.spans.filter { $0.kind == .tool }
        let waited = timeline.time(in: .waiting, now: now)
        let usage = timeline.usage
        return HStack(alignment: .top, spacing: 0) {
            Stat(value: Self.seconds(timeline.time(in: .brain, now: now)),
                 label: brains.count == 1 ? "1 brain call" : "\(brains.count) brain calls")
            Stat(value: Self.seconds(timeline.time(in: .tool, now: now)),
                 label: tools.count == 1 ? "1 tool" : "\(tools.count) tools")
            if waited > 0 {
                Stat(value: Self.seconds(waited), label: "waiting for you")
            }
            Stat(value: usage.total.formatted(), label: "tokens, \(usage.input.formatted()) sent")
        }
    }

    /// "0.4 s", "12 s", "1 min 4 s".
    static func seconds(_ interval: TimeInterval) -> String {
        if interval > 0, interval < 0.05 { return "<\(0.1.formatted(.number.precision(.fractionLength(1)))) s" }
        if interval < 10 { return "\(interval.formatted(.number.precision(.fractionLength(1)))) s" }
        if interval < 60 { return "\(Int(interval.rounded())) s" }
        let whole = Int(interval.rounded())
        return whole % 60 == 0 ? "\(whole / 60) min" : "\(whole / 60) min \(whole % 60) s"
    }
}

private struct Stat: View {
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(Theme.statValue).foregroundStyle(Theme.text).monospacedDigit()
            Text(label).font(Theme.rowDetail).foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Seconds along the top, at quarters of the answer.
private struct Axis: View {
    let total: TimeInterval

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                ForEach(0..<5, id: \.self) { quarter in
                    // The first sits at its start, the last at its end, the rest centred on their mark.
                    let x = proxy.size.width * CGFloat(quarter) / 4
                    let anchor = CGFloat(quarter == 0 ? 0 : quarter == 4 ? 1 : 0.5)
                    Text(AnswerTimelineSheet.seconds(total * Double(quarter) / 4))
                        .font(Theme.meta)
                        .foregroundStyle(Theme.tertiary)
                        .fixedSize()
                        .alignmentGuide(.leading) { $0.width * anchor - x }
                }
            }
            .frame(width: proxy.size.width, alignment: .leading)
        }
        .frame(height: 16)
        .padding(.trailing, 56)
    }
}

private struct Row: View {
    @Environment(AppModel.self) private var model
    let span: TimelineSpan
    let timeline: AnswerTimeline
    let total: TimeInterval
    let now: Date
    let slowest: Bool

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                if span.depth > 0, let agent = model.agent(span.agentID) {
                    AgentAvatar(agent: agent, size: 16)
                } else {
                    Color.clear.frame(width: 16, height: 16)
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(span.title)
                            .font(span.kind == .tool ? Theme.codeFont.weight(.medium) : Theme.rowTitle)
                            .foregroundStyle(span.failed ? Theme.danger : Theme.text)
                        if slowest {
                            Text("Slowest").font(Theme.meta.weight(.semibold)).foregroundStyle(Theme.barSlowest)
                        }
                    }
                    .lineLimit(1)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(Theme.meta)
                            .foregroundStyle(Theme.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            .padding(.leading, CGFloat(span.depth) * 14)
            .frame(width: Theme.timelineLabel, alignment: .leading)
            .help(help)

            GeometryReader { proxy in
                bar(width: proxy.size.width)
                    .frame(height: proxy.size.height, alignment: .center)
            }
            .frame(height: Theme.barHeight)

            Text(AnswerTimelineSheet.seconds(span.duration(now: now)))
                .font(Theme.meta)
                .foregroundStyle(slowest ? Theme.barSlowest : Theme.secondary)
                .frame(width: 56, alignment: .trailing)
        }
        .frame(height: 36)
    }

    /// The bar starts where the step did; a brain's wait for its first word is the fainter part.
    private func bar(width: CGFloat) -> some View {
        let scale = width / CGFloat(total)
        let x = CGFloat(span.start.timeIntervalSince(timeline.start)) * scale
        let length = max(CGFloat(span.duration(now: now)) * scale, 3)
        let lead = min(CGFloat(span.untilFirstWord ?? 0) * scale, length)
        let shape = RoundedRectangle(cornerRadius: Theme.barHeight / 2, style: .continuous)
        return ZStack(alignment: .leading) {
            switch span.kind {
            case .handoff:
                shape.strokeBorder(Theme.hairlineStrong, lineWidth: 1.5)
            case .waiting:
                shape.strokeBorder(Theme.barTool, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2.5]))
            case .brain:
                shape.fill(Theme.barWaiting)
                Rectangle().fill(slowest ? Theme.barSlowest : Theme.barBrain)
                    .frame(width: max(length - lead, 3))
                    .offset(x: lead)
            case .tool:
                shape.fill(slowest ? Theme.barSlowest : Theme.barTool)
            }
        }
        .frame(width: length, height: Theme.barHeight)
        .clipShape(shape)
        .offset(x: min(x, width - length))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var detail: String {
        switch span.kind {
        case .brain:
            var parts = [span.detail]
            if let usage = span.usage, usage.total > 0 {
                parts.append("\(usage.input.formatted()) in, \(usage.output.formatted()) out")
            }
            if span.failed { parts.append("failed") }
            return parts.filter { !$0.isEmpty }.joined(separator: " · ")
        case .handoff:
            return ""
        case .waiting:
            return "an approval card"
        case .tool:
            return span.detail
        }
    }

    private var help: String {
        if let first = span.untilFirstWord {
            return "First word after \(AnswerTimelineSheet.seconds(first))"
        }
        let working = timeline.working(span, now: now)
        guard span.kind == .tool, working < span.duration(now: now) - 0.05 else { return "" }
        return "\(AnswerTimelineSheet.seconds(working)) working, the rest waiting for your OK"
    }
}

private struct Legend: View {
    var body: some View {
        HStack(spacing: 14) {
            item("Brain") { RoundedRectangle(cornerRadius: 3).fill(Theme.barBrain) }
            item("Before its first word") { RoundedRectangle(cornerRadius: 3).fill(Theme.barWaiting) }
            item("Tool") { RoundedRectangle(cornerRadius: 3).fill(Theme.barTool) }
            item("Slowest") { RoundedRectangle(cornerRadius: 3).fill(Theme.barSlowest) }
        }
        .font(Theme.meta)
        .foregroundStyle(Theme.secondary)
    }

    private func item(_ label: String, @ViewBuilder swatch: () -> some View) -> some View {
        HStack(spacing: 5) {
            swatch().frame(width: 12, height: 8)
            Text(label)
        }
    }
}
