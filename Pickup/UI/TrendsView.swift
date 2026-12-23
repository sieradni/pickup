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
                            symbol: "chart.bar.fill",
                            title: "No trends yet",
                            message: "After the first few nights this shows when you sleep, how long, and how steady it is."
                        )
                    } else {
                        picker
                        if current.isEmpty {
                            EmptyCard(
                                symbol: "calendar",
                                title: "Nothing in this range",
                                message: "Choose a longer one to see older nights."
                            )
                        } else {
                            chartCard
                            numbers
                            stages
                        }
                        insightList
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)
            .clearOfStatusBar()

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
        VStack(alignment: .leading, spacing: 2) {
            Text("Trends")
                .font(.pickupTitle)
                .foregroundStyle(Ink.text)
                .accessibilityAddTraits(.isHeader)
            Text(current.isEmpty ? "How you sleep over time" : Provenance.count(current))
                .font(.pickupFootnote)
                .foregroundStyle(Ink.dim)
        }
    }

    private var picker: some View {
        HStack(spacing: 4) {
            ForEach(ranges, id: \.self) { value in
                Button {
                    range = value
                } label: {
                    Text(typeSize.isAccessibilitySize ? shortLabel(value) : label(value))
                        .font(.pickupLabel)
                        .foregroundStyle(range == value ? Ink.bg : Ink.dim)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: Layout.minTarget)
                        .background {
                            if range == value {
                                Capsule().fill(Ink.text)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label(value))
                .accessibilityAddTraits(range == value ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Ink.surface.opacity(0.6), in: Capsule())
    }

    private func label(_ days: Int) -> String {
        switch days {
        case 14: return "2 weeks"
        case 30: return "Month"
        default: return "3 months"
        }
    }

    /// Three equal columns are too narrow for the full words in very large
    /// type. VoiceOver still reads those.
    private func shortLabel(_ days: Int) -> String {
        switch days {
        case 14: return "2 wk"
        case 30: return "1 mo"
        default: return "3 mo"
        }
    }

    // MARK: - When

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle("When you slept")
            NightsTimeline(
                sessions: current,
                goal: store.prefs.goalHours,
                span: range,
                now: store.now
            ) { session in
                editing = NightRef(id: session.id)
            }
            timelineLegend
        }
        .padding(16)
        .card()
    }

    /// What the bar colours mean, in a key that wraps with larger text.
    private var timelineLegend: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 220 : 128), spacing: 10, alignment: .leading)],
            alignment: .leading,
            spacing: 6
        ) {
            legendDot(SleepTint.full, "Near your goal")
            legendDot(SleepTint.slight, "A little short")
            legendDot(SleepTint.short, "Well short")
            legendDot(SleepTint.nap, "Nap")
        }
        .accessibilityElement(children: .combine)
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(label)
                .font(.pickupCaption)
                .foregroundStyle(Ink.dim)
        }
    }

    // MARK: - Numbers

    private var numbers: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionTitle("On average")
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: 16, alignment: .topLeading),
                    count: typeSize.isAccessibilitySize ? 1 : 2
                ),
                alignment: .leading,
                spacing: 18
            ) {
                Tile(value: Fmt.duration(average), label: "asleep a day, naps included")
                Tile(value: percent(Stats.efficiency(current)), label: "of your time in bed asleep")
                Tile(value: clock(nights.map(\.bedtime)), label: "went to bed")
                Tile(value: clock(nights.map(\.wake)), label: "woke up")
                Tile(value: regularity, label: "regular, each day against the one before")
                Tile(value: Fmt.duration(debt), label: "under your goal over the last 7 days")
            }
        }
        .padding(16)
        .card()
    }

    private var average: TimeInterval {
        Stats.dailyAverage(current, days: range, now: store.now)
    }

    private var debt: TimeInterval {
        Stats.debt(store.sessions, goalHours: store.prefs.goalHours, days: 7, now: store.now)
    }

    private func clock(_ dates: [Date]) -> String {
        Stats.averageDate(dates).map(Fmt.clock) ?? "–"
    }

    private func percent(_ share: Double?) -> String {
        guard let share else { return "–" }
        return "\(Int((share * 100).rounded()))%"
    }

    /// Regularity follows the range picker like every number beside it.
    private var regularity: String {
        guard let value = Stats.sri(store.sessions, days: range, now: store.now) else { return "–" }
        return "\(Int(max(0, value).rounded()))%"
    }

    // MARK: - Stages

    @ViewBuilder
    private var stages: some View {
        let shares = StageSplit.shares(nights: nights)
        if let shape = Stats.shape(current), !shares.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle("Stages")
                StageSplitBar(shares: shares)
                StageLegend(shares: shares)
                Text("\(Fmt.duration(shape.onset)) to fall asleep and \(wakings(shape.wakings)) a night, on average.")
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .card()
        }
    }

    private func wakings(_ value: Double) -> String {
        let count = Int(value.rounded())
        return "\(count) waking\(count == 1 ? "" : "s")"
    }

    // MARK: - Insights

    @ViewBuilder
    private var insightList: some View {
        let items = Insights.build(store.sessions, goalHours: store.prefs.goalHours, now: store.now)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle("What stands out")
                ForEach(items) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: item.symbol)
                            .font(.pickupFootnote)
                            .foregroundStyle(Ink.accent)
                            .frame(minWidth: 22)
                            .accessibilityHidden(true)
                        Text(item.text)
                            .font(.pickupLabel)
                            .foregroundStyle(Ink.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .card()
        }
    }
}
