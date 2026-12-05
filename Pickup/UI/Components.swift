import SwiftUI

struct NightRef: Identifiable, Hashable {
    let id: UUID
}

/// Every round icon button in the app, always at least the minimum target.
struct IconButton: View {
    var symbol: String
    /// What the button does. A glyph alone names nothing to VoiceOver.
    var label: String
    var diameter: CGFloat = Layout.minTarget
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.pickupHeadline)
                .foregroundStyle(Ink.dim)
                .frame(width: diameter, height: diameter)
                .background(Ink.surface.opacity(0.55), in: Circle())
                .overlay(Circle().stroke(Ink.line, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct SleepRing: View {
    var progress: Double
    var gradient: LinearGradient
    var lineWidth: CGFloat = 16

    private var trimmed: Double { min(1, max(0.004, progress)) }

    var body: some View {
        ZStack {
            Circle().stroke(Ink.surface, lineWidth: lineWidth)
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

/// One bar per day, height by sleep total, so a night and its naps are read as
/// a single day rather than as separate nights.
struct NightStrip: View {
    var days: [SleepDay]
    var goal: Double

    var body: some View {
        GeometryReader { geo in
            let ordered = Array(days.prefix(28).reversed())
            let peak = max(goal, ordered.map(\.hours).max() ?? goal) * 1.02
            let unit = geo.size.height / CGFloat(peak)

            HStack(alignment: .bottom, spacing: 5) {
                ForEach(ordered) { day in
                    Capsule()
                        .fill(day.hours < goal - 1.5 ? Glow.dawn : Glow.sleep)
                        .frame(height: max(4, CGFloat(day.hours) * unit))
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .bottom) {
                            if day.naps.isEmpty {
                                Color.clear
                            } else {
                                Circle()
                                    .fill(Ink.text.opacity(0.55))
                                    .frame(width: 3, height: 3)
                                    .offset(y: -4)
                            }
                        }
                }
            }
            .frame(height: geo.size.height, alignment: .bottom)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.white.opacity(0.14))
                    .frame(height: 1)
                    .offset(y: -CGFloat(goal) * unit)
            }
        }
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

    private let anchor: Double = 18
    private let hours: Double = 18
    private let gutter: CGFloat = 30

    var body: some View {
        let days = Stats.days(span, now: now)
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
        .frame(height: 208)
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
        let tapped = Double(y / max(1, height)) * hours + anchor
        return found.min { first, second in
            distance(first, tapped) < distance(second, tapped)
        }
    }

    private func distance(_ session: SleepSession, _ hour: Double) -> Double {
        let start = Stats.minuteOfNight(session.bedtime) / 60
        let end = start + session.window / 3600
        if hour < start { return start - hour }
        if hour > end { return hour - end }
        return 0
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize, days: [Date]) {
        let width = max(1, size.width - gutter)
        let slot = width / CGFloat(max(days.count, 1))
        let barWidth = max(2.5, min(9, slot * 0.68))

        for hour in stride(from: 0.0, through: hours, by: 3.0) {
            let y = size.height * CGFloat(hour / hours)
            var line = Path()
            line.move(to: CGPoint(x: gutter, y: y))
            line.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(line, with: .color(Ink.line), lineWidth: 1)

            let clock = Int((anchor + hour).truncatingRemainder(dividingBy: 24))
            context.draw(
                Text(String(format: "%02d", clock))
                    .font(.pickupMicro)
                    .foregroundStyle(Ink.faded),
                at: CGPoint(x: gutter - 7, y: y),
                anchor: .trailing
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
                let start = Stats.minuteOfNight(entry.bedtime) / 60
                let from = min(max(0, start), hours - 0.2)
                let to = min(hours, from + max(0.25, entry.window / 3600))
                let top = size.height * CGFloat(from / hours)
                let bottom = size.height * CGFloat(to / hours)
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
        if session.kind == .nap { return Color(hex: 0xFFC46B) }
        if session.hours < goal - 1.5 { return Color(hex: 0xFF8A6B) }
        if session.hours < goal - 0.5 { return Color(hex: 0x9A7BFF) }
        return Color(hex: 0x6E7BFF)
    }
}

struct Tile: View {
    var symbol: String
    var value: String
    var label: String
    var tint: Color = Ink.accent


    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol)
                .font(.pickupCaption)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.pickupValue)
                    .monospacedDigit()
                    .foregroundStyle(Ink.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text(label)
                    .font(.pickupMicro)
                    .foregroundStyle(Ink.faded)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Ink.surface.opacity(0.45), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Ink.line, lineWidth: 1)
        )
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

/// The first-run card Now, Trends and Log share, so an empty screen always says
/// the same thing about what will fill it.
struct EmptyCard: View {
    var symbol: String
    var title: String
    var message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(.largeTitle, design: .rounded, weight: .light))
                .foregroundStyle(Ink.surface)
            Text(title)
                .font(.pickupLabel)
                .foregroundStyle(Ink.text)
            Text(message)
                .font(.pickupCaption)
                .foregroundStyle(Ink.dim)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(action: action) {
                    HStack(spacing: 8) {
                        Image(systemName: "plus")
                        Text(actionTitle)
                    }
                    .font(.pickupHeadline)
                    .foregroundStyle(Ink.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: Layout.rowHeight)
                    .background(Glow.sleep, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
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
