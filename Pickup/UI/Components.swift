import SwiftUI

struct NightRef: Identifiable, Hashable {
    let id: UUID
}

/// The face of every round icon control, always at least the minimum target.
/// Buttons and menus share it.
struct IconFace: View {
    var symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.pickupHeadline)
            .foregroundStyle(Ink.text)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .padding(8)
            .frame(minWidth: Layout.minTarget, minHeight: Layout.minTarget)
            .background(Ink.control, in: Circle())
            .contentShape(Circle())
    }
}

struct SleepRing: View {
    var progress: Double
    var gradient: LinearGradient
    var lineWidth: CGFloat = 16

    /// Nothing slept is an empty ring: a round cap would draw a dot.
    private var started: Bool { progress > 0.002 }
    private var trimmed: Double { min(1, max(0, progress)) }

    var body: some View {
        ZStack {
            Circle().stroke(Ink.surface, lineWidth: lineWidth)
            if started { arc }
        }
    }

    private var arc: some View {
        ZStack {
            Circle()
                .trim(from: 0, to: trimmed)
                .stroke(gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.5), value: progress)
            Circle()
                .trim(from: 0, to: trimmed)
                .stroke(gradient, lineWidth: lineWidth)
                .rotationEffect(.degrees(-90))
                .blur(radius: 16)
                .opacity(0.5)
                .animation(.easeInOut(duration: 0.5), value: progress)
        }
    }
}

/// The title over a card. Every card on every screen is headed the same way.
struct SectionTitle: View {
    var text: String
    var trailing: String? = nil

    init(_ text: String, trailing: String? = nil) {
        self.text = text
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(text)
                .font(.pickupHeadline)
                .foregroundStyle(Ink.text)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let trailing {
                Text(trailing)
                    .font(.pickupFootnote)
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
            }
        }
    }
}

/// The two weights of button a card carries: one answer to lead with, and the
/// others beside it.
struct PillButton: View {
    var title: String
    var primary = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.pickupHeadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(primary ? Ink.onAccent : Ink.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .frame(minHeight: Layout.minTarget)
                .background {
                    if primary {
                        Capsule().fill(Glow.sleep)
                    } else {
                        Capsule().fill(Ink.control)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A title with its value or control beside it, or above it once the type is
/// too large for both to fit on a line.
struct AdaptiveRow<Title: View, Control: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder var title: Title
    @ViewBuilder var control: Control

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                title
                control
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: 12) {
                title
                Spacer(minLength: 6)
                control
            }
        }
    }
}

/// Buttons side by side, or stacked once the type is too large to share a line.
struct ButtonPair<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder var content: Content

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 10) { content }
        } else {
            HStack(spacing: 10) { content }
        }
    }
}

/// Something the app needs an answer to: what it is, the times it is about, why
/// it is asking, and the answers.
struct AskCard<Actions: View>: View {
    var symbol: String
    var title: String
    var times: String? = nil
    var message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text(title).foregroundStyle(Ink.text)
                } icon: {
                    Image(systemName: symbol).foregroundStyle(Ink.accent)
                }
                .font(.pickupHeadline)
                .accessibilityAddTraits(.isHeader)
                if let times {
                    Text(times)
                        .font(.pickupLabel)
                        .monospacedDigit()
                        .foregroundStyle(Ink.text)
                }
                Text(message)
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            actions
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .card()
    }
}

/// One session in a list, the same on Now and in the Log: when, what, how the
/// app knows, and how long.
struct SessionRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var session: SleepSession
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            if typeSize.isAccessibilitySize {
                stacked
            } else {
                line
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Provenance.spoken(session))
        .accessibilityHint("Opens it to adjust")
    }

    /// Very large type has no room for a second column.
    private var stacked: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Fmt.duration(session.asleep))
                .font(.pickupHeadline)
                .foregroundStyle(Ink.text)
            Text(Fmt.span(session.bedtime, session.wake))
                .font(.pickupFootnote)
                .foregroundStyle(Ink.text)
            Text(Provenance.detail(session))
                .font(.pickupCaption)
                .foregroundStyle(Ink.dim)
        }
        .monospacedDigit()
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private var line: some View {
        HStack(spacing: 12) {
            Image(systemName: session.kind.symbol)
                .font(.pickupFootnote)
                .foregroundStyle(session.kind == .nap ? SleepTint.nap : SleepTint.full)
                .frame(minWidth: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(Fmt.span(session.bedtime, session.wake))
                    .font(.pickupLabel)
                    .monospacedDigit()
                    .foregroundStyle(Ink.text)
                Text(Provenance.detail(session))
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.faded)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 6)
            Text(Fmt.duration(session.asleep))
                .font(.pickupLabel)
                .monospacedDigit()
                .foregroundStyle(Ink.text)
                .lineLimit(1)
            Image(systemName: "chevron.right")
                .font(.pickupMicro)
                .foregroundStyle(Ink.faded)
        }
        .padding(.vertical, 6)
        .frame(minHeight: Layout.minTarget)
        .contentShape(Rectangle())
    }
}

/// One bar per day, height by sleep total, so a night and its naps are read as
/// a single day. A day with nothing on it keeps its place as a gap.
struct NightStrip: View {
    var days: [SleepDay]
    var goal: Double
    var span: Int = 14
    var now: Date = Date()

    private struct Slot: Identifiable {
        let date: Date
        let day: SleepDay?
        var id: Date { date }
    }

    private var slots: [Slot] {
        let known = Dictionary(days.map { ($0.day, $0) }, uniquingKeysWith: { first, _ in first })
        return Stats.days(span, now: now).map { Slot(date: $0, day: known[$0]) }
    }

    var body: some View {
        GeometryReader { geo in
            let peak = max(goal, days.map(\.hours).max() ?? goal) * 1.02
            let unit = geo.size.height / CGFloat(max(peak, 1))

            HStack(alignment: .bottom, spacing: 5) {
                ForEach(slots) { slot in
                    bar(slot, unit: unit)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: geo.size.height, alignment: .bottom)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.white.opacity(0.22))
                    .frame(height: 1)
                    .offset(y: -CGFloat(goal) * unit)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    @ViewBuilder
    private func bar(_ slot: Slot, unit: CGFloat) -> some View {
        if let day = slot.day {
            Capsule()
                .fill(day.hours < goal - 1.5 ? Glow.dawn : Glow.sleep)
                .frame(height: max(4, CGFloat(day.hours) * unit))
        } else {
            Capsule()
                .fill(Ink.faded.opacity(0.35))
                .frame(height: 3)
        }
    }

    private var accessibilitySummary: String {
        let labels = slots.map { slot -> String in
            let date = slot.date.formatted(.dateTime.weekday(.abbreviated).day())
            guard let day = slot.day else { return "\(date) nothing" }
            return "\(date) \(Fmt.duration(day.asleep))"
        }
        return "Last \(span) days: " + labels.joined(separator: ", ")
    }
}

/// One slot per day rather than per session, so a day with nothing on it reads
/// as a gap instead of closing ranks with its neighbours. Every session of a
/// day is drawn at its own clock time, which is what makes naps visible.
struct NightsTimeline: View {
    var sessions: [SleepSession]
    var goal: Double
    var span: Int = 30
    var now: Date = Date()
    var onSelect: ((SleepSession) -> Void)? = nil

    /// Room for the hours down the side, which grow with the type.
    @ScaledMetric(relativeTo: .caption2) private var gutter: CGFloat = 40

    private var scale: TimelineScale { TimelineScale(sessions) }

    var body: some View {
        let days = Stats.days(span, now: now)
        VStack(spacing: 6) {
            chart(days)
            HStack {
                Text(days.first?.formatted(.dateTime.day().month(.abbreviated)) ?? "")
                Spacer()
                Text("Today")
            }
            .font(.pickupCaption)
            .foregroundStyle(Ink.faded)
            .padding(.leading, gutter)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sleep timeline, last \(span) days")
        .accessibilityValue(accessibilitySummary)
    }

    private func chart(_ days: [Date]) -> some View {
        GeometryReader { geo in
            Canvas { context, size in
                draw(&context, size: size, days: days)
            }
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture()
                    .onEnded { value in
                        guard let onSelect else { return }
                        let width = max(1, geo.size.width - gutter)
                        let slot = width / CGFloat(max(days.count, 1))
                        let index = Int((value.location.x - gutter) / slot)
                        guard index >= 0, index < days.count else { return }
                        guard let selected = self.session(on: days[index], at: value.location.y, height: geo.size.height) else { return }
                        onSelect(selected)
                    }
            )
        }
        .frame(height: 220)
    }

    private var accessibilitySummary: String {
        "\(Provenance.count(sessions)). Goal \(Fmt.goal(goal))."
    }

    private func entries(on day: Date) -> [SleepSession] {
        let calendar = Calendar.current
        return sessions
            .filter { calendar.isDate($0.day, inSameDayAs: day) }
            .sorted { $0.bedtime < $1.bedtime }
    }

    /// The session nearest the tap, so a night and a nap on the same day are
    /// each reachable.
    private func session(on day: Date, at y: CGFloat, height: CGFloat) -> SleepSession? {
        let found = entries(on: day)
        guard !found.isEmpty else { return nil }
        let scale = scale
        let tapped = Double(y / max(1, height)) * scale.hours
        return found.min { first, second in
            distance(scale.span(first), tapped) < distance(scale.span(second), tapped)
        }
    }

    private func distance(_ span: (from: Double, to: Double), _ hour: Double) -> Double {
        if hour < span.from { return span.from - hour }
        if hour > span.to { return hour - span.to }
        return 0
    }

    /// An hour the way this phone writes one: "18" or "6 PM".
    private func hourLabel(_ offset: Double) -> String {
        let hour = TimelineScale.clock(offset)
        guard let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: now) else {
            return "\(hour)"
        }
        return date.formatted(.dateTime.hour())
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize, days: [Date]) {
        let scale = scale
        let hours = scale.hours
        let width = max(1, size.width - gutter)
        let slot = width / CGFloat(max(days.count, 1))
        let barWidth = max(2.5, min(9, slot * 0.68))

        for hour in stride(from: 0.0, through: hours, by: 6.0) {
            let y = size.height * CGFloat(hour / hours)
            var line = Path()
            line.move(to: CGPoint(x: gutter, y: y))
            line.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(line, with: .color(Ink.line), lineWidth: 1)

            // The first and last labels sit inside the chart, not half off it.
            let edge: UnitPoint = hour == 0 ? .topTrailing : (hour >= hours ? .bottomTrailing : .trailing)
            context.draw(
                Text(hourLabel(hour))
                    .font(.pickupMicro)
                    .foregroundColor(Ink.faded),
                at: CGPoint(x: gutter - 7, y: y),
                anchor: edge
            )
        }

        for (index, day) in days.enumerated() {
            let x = gutter + slot * (CGFloat(index) + 0.5)
            let found = entries(on: day)
            guard !found.isEmpty else {
                var tick = Path()
                tick.move(to: CGPoint(x: x, y: size.height * 0.46))
                tick.addLine(to: CGPoint(x: x, y: size.height * 0.54))
                context.stroke(tick, with: .color(Ink.faded.opacity(0.4)), lineWidth: 1.5)
                continue
            }
            for entry in found {
                let span = scale.span(entry)
                let top = size.height * CGFloat(span.from / hours)
                let bottom = size.height * CGFloat(span.to / hours)
                let rect = CGRect(
                    x: x - barWidth / 2,
                    y: top,
                    width: barWidth,
                    height: max(3, bottom - top)
                )
                context.fill(
                    Path(roundedRect: rect, cornerRadius: barWidth / 2),
                    with: .color(tint(entry))
                )
            }
        }
    }

    private func tint(_ session: SleepSession) -> Color {
        if session.kind == .nap { return SleepTint.nap }
        if session.hours < goal - 1.5 { return SleepTint.short }
        if session.hours < goal - 0.5 { return SleepTint.slight }
        return SleepTint.full
    }
}

/// One number and what it is.
struct Tile: View {
    var value: String
    var label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.pickupValue)
                .monospacedDigit()
                .foregroundStyle(Ink.text)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Text(label)
                .font(.pickupCaption)
                .foregroundStyle(Ink.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(value)")
    }
}

/// One stage's part of the sleep it was measured in, ready to draw.
struct StageShare: Identifiable {
    let kind: StageKind
    let share: Double

    var id: String { kind.rawValue }
}

/// Turns stage samples into shares of the measured time, awake included, so
/// the share beside a bar adds up to the bar itself. A session that only
/// carries the awake stretches the phone saw has no sleep to break down.
enum StageSplit {
    static func shares(_ stages: [Stage]) -> [StageShare] {
        let kept = stages.filter { $0.duration >= 60 }
        guard kept.contains(where: { $0.kind != .awake }) else { return [] }
        let total = kept.reduce(0) { $0 + $1.duration }
        guard total > 0 else { return [] }
        let order: [StageKind] = [.deep, .core, .rem, .unspecified, .awake]
        return order.compactMap { kind -> StageShare? in
            let sum = kept.filter { $0.kind == kind }.reduce(0) { $0 + $1.duration }
            guard sum > 0 else { return nil }
            return StageShare(kind: kind, share: sum / total)
        }
    }

    /// The split over several sessions, counting only those with real sleep
    /// stages so a phone-detected awake mark cannot skew the mix.
    static func shares(nights: [SleepSession]) -> [StageShare] {
        let measured = nights.filter { night in
            night.stages.contains { $0.duration >= 60 && $0.kind != .awake }
        }
        return shares(measured.flatMap { $0.stages })
    }

    static func name(_ kind: StageKind) -> String {
        switch kind {
        case .deep: return "Deep"
        case .core: return "Core"
        case .rem: return "REM"
        case .awake: return "Awake"
        case .unspecified: return "Sleep"
        }
    }

    static func percent(_ share: Double) -> String {
        "\(Int((share * 100).rounded()))%"
    }
}

/// A stacked bar of the stages, coloured the same way as the editor's bar.
struct StageSplitBar: View {
    var shares: [StageShare]
    var height: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let gap = CGFloat(max(0, shares.count - 1)) * 1.5
            let room = max(1, geo.size.width - gap)
            HStack(spacing: 1.5) {
                ForEach(shares) { share in
                    Rectangle()
                        .fill(StageInk.color(share.kind))
                        .frame(width: max(1.5, room * CGFloat(share.share)))
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shares.map { "\(StageSplit.name($0.kind)) \(StageSplit.percent($0.share))" }.joined(separator: ", "))
    }
}

/// The colour key beside a stage bar, so a colour is never the only label.
struct StageLegend: View {
    var shares: [StageShare]

    private let columns = [GridItem(.adaptive(minimum: 92), spacing: 8, alignment: .leading)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
            ForEach(shares) { share in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(StageInk.color(share.kind))
                        .frame(width: 8, height: 8)
                    Text(StageSplit.name(share.kind))
                        .font(.pickupCaption)
                        .foregroundStyle(Ink.dim)
                    Text(StageSplit.percent(share.share))
                        .font(.pickupCaption)
                        .monospacedDigit()
                        .foregroundStyle(Ink.faded)
                }
            }
        }
    }
}

struct CardBackground: ViewModifier {
    var radius: CGFloat = 22

    func body(content: Content) -> some View {
        content
            .background(Ink.surface.opacity(0.38), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Ink.line, lineWidth: 1)
            )
    }
}

extension View {
    func card(radius: CGFloat = 22) -> some View {
        modifier(CardBackground(radius: radius))
    }
}

/// The one undo after a session is removed, so deleting reads the same from
/// Now, Trends and Log.
struct UndoBanner: View {
    var label: String
    var undo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "trash")
                .font(.pickupCaption)
                .foregroundStyle(Ink.dim)
            Text(label)
                .font(.pickupFootnote)
                .foregroundStyle(Ink.text)
            Spacer(minLength: 0)
            Button("Undo", action: undo)
                .font(.pickupHeadline)
                .foregroundStyle(Ink.accent)
                .frame(minHeight: Layout.minTarget)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Ink.surface, in: Capsule())
        .overlay(Capsule().stroke(Ink.line, lineWidth: 1))
        .padding(.horizontal, 22)
        .padding(.bottom, 12)
    }
}

/// What an empty screen says about what will fill it.
struct EmptyCard: View {
    var symbol: String
    var title: String
    var message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol)
                .font(.pickupTitle)
                .foregroundStyle(Ink.accent)
                .accessibilityHidden(true)
            Text(title)
                .font(.pickupHeadline)
                .foregroundStyle(Ink.text)
            Text(message)
                .font(.pickupFootnote)
                .foregroundStyle(Ink.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .card()
    }
}

/// A save or read that failed, said out loud instead of showing an empty log.
struct StorageNotice: View {
    var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.pickupMicro)
            Text(text)
                .font(.pickupCaption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Ink.warning)
        .padding(12)
        .background(
            Ink.warning.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }
}
