import SwiftUI

struct TrendsView: View {
    @EnvironmentObject private var store: Store
    @State private var range = 30
    @State private var editing: NightRef?

    private let ranges = [14, 30, 90]

    var body: some View {
        ZStack {
            NightSky()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    picker
                    chartCard
                    tiles
                    stages
                    insightList
                }
                .padding(.horizontal, 22)
                .padding(.top, 10)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)
        }
        .sheet(item: $editing) { ref in
            NightSheet(nightID: ref.id).environmentObject(store)
        }
    }

    private var current: [SleepNight] {
        Stats.window(store.nights, days: range, now: store.now)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Trends")
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .foregroundStyle(Ink.text)
            Text(current.isEmpty ? "—" : "\(current.count) nights")
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Ink.dim)
        }
    }

    private var picker: some View {
        HStack(spacing: 4) {
            ForEach(ranges, id: \.self) { value in
                Button {
                    withAnimation(.snappy(duration: 0.18)) { range = value }
                } label: {
                    Text(label(value))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(range == value ? Ink.bg : Ink.dim)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background {
                            if range == value {
                                Capsule().fill(Ink.text)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Ink.surface.opacity(0.4), in: Capsule())
        .overlay(Capsule().stroke(Ink.line, lineWidth: 1))
    }

    private func label(_ days: Int) -> String {
        switch days {
        case 14: return "2W"
        case 30: return "1M"
        default: return "3M"
        }
    }

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("NIGHTS")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(1.6)
                    .foregroundStyle(Ink.faded)
                Spacer()
                Text(current.isEmpty ? "—" : Fmt.compact(Stats.average(current)))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
            }
            NightsTimeline(nights: current, goal: store.prefs.goalHours)
        }
        .padding(16)
        .card()
    }

    private var tiles: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
            spacing: 10
        ) {
            Tile(symbol: "bed.double.fill", value: Fmt.compact(Stats.average(current)), label: "average")
            Tile(
                symbol: "moon.zzz.fill",
                value: Stats.averageDate(current.map(\.bedtime)).map(Fmt.clock) ?? "—",
                label: "bedtime"
            )
            Tile(
                symbol: "waveform.path.ecg",
                value: regularity,
                label: "regularity",
                tint: Color(hex: 0x5FE3B0)
            )
            Tile(
                symbol: "hourglass",
                value: "\(Fmt.hours(Stats.debt(current, goalHours: store.prefs.goalHours, days: min(range, 7))))h",
                label: "debt",
                tint: Color(hex: 0xFF9C6B)
            )
        }
    }

    private var regularity: String {
        guard let value = Stats.sri(store.nights) else { return "—" }
        return "\(Int(max(0, value).rounded()))%"
    }

    @ViewBuilder
    private var stages: some View {
        if let shape = Stats.shape(current) {
            VStack(alignment: .leading, spacing: 14) {
                Text("STAGES")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(1.6)
                    .foregroundStyle(Ink.faded)
                HStack(spacing: 0) {
                    metric(Fmt.duration(shape.onset), caption: "onset")
                    rule
                    metric("\(Int(shape.wakings.rounded()))", caption: "wakes")
                    rule
                    metric("\(Int((shape.deep * 100).rounded()))%", caption: "deep")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .card()
        }
    }

    private func metric(_ value: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Ink.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(caption)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Ink.faded)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rule: some View {
        Rectangle()
            .fill(Ink.line)
            .frame(width: 1, height: 30)
            .padding(.horizontal, 12)
    }

    private var insightList: some View {
        let items = Insights.build(store.nights, goalHours: store.prefs.goalHours)
        return VStack(spacing: 8) {
            ForEach(items) { item in
                HStack(spacing: 12) {
                    Image(systemName: item.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Ink.dim)
                        .frame(width: 22)
                    Text(item.value)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Ink.text)
                    Text(item.label)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(Ink.dim)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    Ink.surface.opacity(0.34),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            }
        }
    }
}
