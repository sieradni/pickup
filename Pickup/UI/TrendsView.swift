import SwiftUI

struct TrendsView: View {
    @EnvironmentObject private var store: Store
    @State private var range = 30
    @State private var editing: NightRef?
    @Environment(\.dynamicTypeSize) private var typeSize

    private let ranges = [14, 30, 90]

    var body: some View {
        ZStack(alignment: .bottom) {
            NightSky()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if store.sessions.isEmpty {
                        EmptyCard(
                            symbol: "chart.bar.xaxis",
                            title: "No trends yet",
                            message: "Averages, regularity and sleep debt appear here once there is a night to read them from."
                        )
                        .padding(.top, 8)
                    } else {
                        picker
                        chartCard
                        tiles
                        stages
                        insightList
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 10)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)

            if let label = store.undoLabel {
                UndoBanner(label: label) { store.undoLastChange() }
            }
        }
        .sheet(item: $editing) { ref in
            NightSheet(nightID: ref.id).environmentObject(store)
        }
    }

    private var current: [SleepSession] {
        Stats.window(store.sessions, days: range, now: store.now)
    }

    private var nights: [SleepSession] {
        Stats.nightSessions(current)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Trends")
                .font(.pickupTitle)
                .foregroundStyle(Ink.text)
            Text(current.isEmpty ? "—" : "\(nights.count) nights · \(current.count - nights.count) naps")
                .font(.pickupFootnote)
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
                        .font(.pickupFootnote)
                        .foregroundStyle(range == value ? Ink.bg : Ink.dim)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: Layout.minTarget)
                        .contentShape(Capsule())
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
                Text("SLEEP")
                    .font(.pickupMicro)
                    .tracking(1.6)
                    .foregroundStyle(Ink.faded)
                Spacer()
                Text(current.isEmpty ? "—" : "\(Fmt.duration(Stats.dailyAverage(current, days: range, now: store.now))) / day")
                    .font(.pickupCaption)
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
            }
            NightsTimeline(
                sessions: current,
                goal: store.prefs.goalHours,
                span: range,
                now: store.now
            ) { session in
                editing = NightRef(id: session.id)
            }
            timelineLegend
            Text(timelineNote)
                .font(.pickupMicro)
                .foregroundStyle(Ink.faded)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .card()
    }

    /// What the bar colours mean, in a key that wraps with larger text.
    private var timelineLegend: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 76), spacing: 10, alignment: .leading)],
            alignment: .leading,
            spacing: 6
        ) {
            legendDot(SleepTint.full, "Night")
            legendDot(SleepTint.slight, "Slightly short")
            legendDot(SleepTint.short, "Well short")
            legendDot(SleepTint.nap, "Nap")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Night, slightly short, well short, nap")
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.pickupMicro)
                .foregroundStyle(Ink.dim)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private var timelineNote: String {
        "Tap a bar to open that session. Colours compare each night with your \(Fmt.goal(store.prefs.goalHours)) goal."
    }

    private var tileColumns: [GridItem] {
        if typeSize.isAccessibilitySize {
            return [GridItem(.flexible())]
        }
        return [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10)
        ]
    }

    private var tiles: some View {
        LazyVGrid(columns: tileColumns, spacing: 10) {
            Tile(
                symbol: "bed.double.fill",
                value: Fmt.duration(Stats.dailyAverage(current, days: range, now: store.now)),
                label: "average / day"
            )
            Tile(
                symbol: "moon.zzz.fill",
                value: Stats.averageDate(nights.map(\.bedtime)).map(Fmt.clock) ?? "—",
                label: "average bedtime",
                tint: Ink.dim
            )
            Tile(
                symbol: "waveform.path.ecg",
                value: regularity,
                label: "regularity",
                tint: Ink.positive
            )
            Tile(
                symbol: "hourglass",
                value: "\(Fmt.hours(Stats.debt(current, goalHours: store.prefs.goalHours, days: min(range, 7), now: store.now)))h",
                label: "debt · 7d",
                tint: Ink.warning
            )
            Tile(symbol: "checkmark.circle", value: coverage, label: "nights logged")
            Tile(symbol: "speedometer", value: efficiency, label: "time asleep in bed")
            Tile(
                symbol: "sun.horizon.fill",
                value: "\(Stats.napSessions(current).count)",
                label: "naps",
                tint: SleepTint.nap
            )
        }
    }

    private var coverage: String {
        guard let value = Stats.coverage(current, days: range, now: store.now) else { return "—" }
        return "\(Int((value * 100).rounded()))%"
    }

    private var efficiency: String {
        guard let value = Stats.efficiency(current) else { return "—" }
        return "\(Int((value * 100).rounded()))%"
    }

    private var regularity: String {
        // Regularity follows the range picker like every tile beside it.
        guard let value = Stats.sri(store.sessions, days: range, now: store.now) else { return "—" }
        return "\(Int(max(0, value).rounded()))%"
    }

    @ViewBuilder
    private var stages: some View {
        if let shape = Stats.shape(current) {
            VStack(alignment: .leading, spacing: 14) {
                Text("STAGES")
                    .font(.pickupMicro)
                    .tracking(1.6)
                    .foregroundStyle(Ink.faded)
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 12) {
                        metric(Fmt.duration(shape.onset), caption: "onset")
                        metric("\(Int(shape.wakings.rounded()))", caption: "wakes")
                        metric(deepPercent(shape.deep), caption: "deep")
                    }
                } else {
                    HStack(spacing: 0) {
                        metric(Fmt.duration(shape.onset), caption: "onset")
                        rule
                        metric("\(Int(shape.wakings.rounded()))", caption: "wakes")
                        rule
                        metric(deepPercent(shape.deep), caption: "deep")
                    }
                }
                if !stageShares.isEmpty {
                    StageSplitBar(shares: stageShares)
                    StageLegend(shares: stageShares)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .card()
        }
    }

    /// The measured stages of the nights in the selected range, as one split.
    private var stageShares: [StageShare] {
        StageSplit.shares(nights: nights)
    }

    /// The deep share shown on the card, read from the same split as the bar
    /// beside it so the number and the key always agree.
    private func deepPercent(_ fallback: Double) -> String {
        if let deep = stageShares.first(where: { $0.kind == .deep }) {
            return StageSplit.percent(deep.share)
        }
        return StageSplit.percent(fallback)
    }

    private func metric(_ value: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.pickupValue)
                .monospacedDigit()
                .foregroundStyle(Ink.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(caption)
                .font(.pickupMicro)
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
        let items = Insights.build(store.sessions, goalHours: store.prefs.goalHours, now: store.now)
        return VStack(spacing: 8) {
            ForEach(items) { item in
                HStack(spacing: 12) {
                    Image(systemName: item.symbol)
                        .font(.pickupFootnote)
                        .foregroundStyle(Ink.dim)
                        .frame(minWidth: 22, alignment: .leading)
                    Text(item.value)
                        .font(.pickupHeadline)
                        .monospacedDigit()
                        .foregroundStyle(Ink.text)
                    Text(item.label)
                        .font(.pickupFootnote)
                        .foregroundStyle(Ink.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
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
