import SwiftUI

struct NightRef: Identifiable, Hashable {
    let id: UUID
}

/// Every round icon button in the app, always at least the minimum target.
struct IconButton: View {
    var symbol: String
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

struct NightStrip: View {
    var nights: [SleepNight]
    var goal: Double

    var body: some View {
        GeometryReader { geo in
            let ordered = Array(nights.prefix(28).reversed())
            let peak = max(goal, ordered.map(\.hours).max() ?? goal) * 1.02
            let unit = geo.size.height / CGFloat(peak)

            HStack(alignment: .bottom, spacing: 5) {
                ForEach(ordered) { night in
                    Capsule()
                        .fill(night.hours < goal - 1.5 ? Glow.dawn : Glow.sleep)
                        .frame(height: max(4, CGFloat(night.hours) * unit))
                        .frame(maxWidth: .infinity)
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

struct NightsTimeline: View {
    var nights: [SleepNight]
    var goal: Double

    private let anchor: Double = 18
    private let span: Double = 18

    var body: some View {
        Canvas { context, size in
            let gutter: CGFloat = 30
            let ordered = Array(nights.prefix(90).reversed())
            let width = max(1, size.width - gutter)
            let slot = width / CGFloat(max(ordered.count, 1))
            let barWidth = max(2.5, min(9, slot * 0.68))

            for hour in stride(from: 0.0, through: span, by: 3.0) {
                let y = size.height * CGFloat(hour / span)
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

            for (index, night) in ordered.enumerated() {
                let x = gutter + slot * (CGFloat(index) + 0.5)
                let start = Stats.minuteOfNight(night.bedtime) / 60
                let from = min(max(0, start), span - 0.2)
                let to = min(span, from + max(0.25, night.window / 3600))
                let top = size.height * CGFloat(from / span)
                let bottom = size.height * CGFloat(to / span)
                let rect = CGRect(
                    x: x - barWidth / 2,
                    y: top,
                    width: barWidth,
                    height: max(3, bottom - top)
                )
                context.fill(
                    Path(roundedRect: rect, cornerRadius: barWidth / 2),
                    with: .color(tint(night))
                )
            }
        }
        .frame(height: 208)
    }

    private func tint(_ night: SleepNight) -> Color {
        if night.hours < goal - 1.5 { return Color(hex: 0xFF8A6B) }
        if night.hours < goal - 0.5 { return Color(hex: 0x9A7BFF) }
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
