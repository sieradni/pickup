import SwiftUI

struct LogView: View {
    @EnvironmentObject private var store: Store

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var editing: NightRef?
    @State private var adding: NewSession?
    @State private var clearing: Clearing?
    @ScaledMetric(relativeTo: .title3) private var dayWidth: CGFloat = 34

    /// What the header menu can clear in one go.
    private enum Clearing: String, Identifiable {
        case naps
        case all

        var id: String { rawValue }
        var kind: SessionKind? { self == .naps ? .nap : nil }
        var title: String { self == .naps ? "Remove detected naps?" : "Remove everything detected?" }
    }

    private struct DayEntry: Identifiable {
        let day: Date
        let sessions: [SleepSession]

        var id: Date { day }
        var total: TimeInterval { sessions.reduce(0) { $0 + $1.asleep } }
    }

    private struct MonthGroup: Identifiable {
        let month: Date
        let entries: [DayEntry]
        var id: Date { month }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            NightSky()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header
                    if store.sessions.isEmpty {
                        EmptyCard(
                            symbol: "moon.stars.fill",
                            title: "No sleep yet",
                            message: "Nights and naps are listed here as they are recorded. Add one you remember with the plus above, on any date."
                        )
                        .padding(.top, 18)
                    } else {
                        ForEach(groups) { group in
                            Text(group.month.formatted(.dateTime.month(.wide).year()))
                                .font(.pickupHeadline)
                                .foregroundStyle(Ink.text)
                                .accessibilityAddTraits(.isHeader)
                                .padding(.top, 24)
                                .padding(.bottom, 8)

                            ForEach(group.entries) { entry in
                                dayRow(entry)
                                Rectangle()
                                    .fill(Ink.line)
                                    .frame(height: 1)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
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
        .sheet(item: $adding) { item in
            NightSheet(nightID: nil, day: item.day, kind: item.kind, now: store.now)
                .environmentObject(store)
        }
        .confirmationDialog(
            clearing?.title ?? "",
            isPresented: Binding(
                get: { clearing != nil },
                set: { if !$0 { clearing = nil } }
            ),
            titleVisibility: .visible,
            presenting: clearing
        ) { choice in
            Button("Remove \(store.detected(kind: choice.kind).count)", role: .destructive) {
                store.deleteDetected(kind: choice.kind)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("What you entered or corrected stays, and so does sleep from Apple Health. The removed times are not detected again. You can undo for a few seconds.")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Log")
                    .font(.pickupTitle)
                    .foregroundStyle(Ink.text)
                    .accessibilityAddTraits(.isHeader)
                Text(summary)
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
            }
            Spacer()
            if !store.detected().isEmpty {
                Menu {
                    if !store.detected(kind: .nap).isEmpty {
                        Button("Remove detected naps", role: .destructive) { clearing = .naps }
                    }
                    Button("Remove everything detected", role: .destructive) { clearing = .all }
                } label: {
                    IconFace(symbol: "ellipsis")
                }
                .accessibilityLabel("More")
            }
            Menu {
                Button {
                    adding = NewSession(day: dayToAdd, kind: .night)
                } label: {
                    Label("Night", systemImage: SessionKind.night.symbol)
                }
                Button {
                    adding = NewSession(day: store.now, kind: .nap)
                } label: {
                    Label("Nap", systemImage: SessionKind.nap.symbol)
                }
            } label: {
                IconFace(symbol: "plus")
            }
            .accessibilityLabel("Add a session")
        }
        .padding(.top, 10)
    }

    private var summary: String {
        guard !store.sessions.isEmpty else { return "Every night and nap" }
        return Provenance.count(store.sessions)
    }

    /// The most recent day without a night, since that is the one most often
    /// typed in. Today when nothing is missing lately.
    private var dayToAdd: Date {
        store.missingDays(back: 3).first ?? store.now
    }

    // MARK: - Days

    /// The last 30 days are listed one by one, so a day with no sleep is a row
    /// to fill in rather than an absence to hunt for. They start where the log
    /// does: a new log is not a month of empty rows.
    private var groups: [MonthGroup] {
        let calendar = Calendar.current
        let byDay = Dictionary(
            SleepDays.group(store.sessions).map { ($0.day, $0.sessions) },
            uniquingKeysWith: { first, _ in first }
        )
        let first = byDay.keys.min() ?? store.now
        let days = Set(byDay.keys).union(Stats.days(30, now: store.now).filter { $0 >= first })

        var buckets: [Date: [DayEntry]] = [:]
        for day in days {
            let parts = calendar.dateComponents([.year, .month], from: day)
            guard let month = calendar.date(from: parts) else { continue }
            buckets[month, default: []].append(DayEntry(day: day, sessions: byDay[day] ?? []))
        }
        return buckets.keys.sorted(by: >).map { key in
            MonthGroup(month: key, entries: (buckets[key] ?? []).sorted { $0.day > $1.day })
        }
    }

    @ViewBuilder
    private func dayRow(_ entry: DayEntry) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.day.formatted(.dateTime.weekday(.wide).day()))
                    .font(.pickupHeadline)
                    .foregroundStyle(Ink.dim)
                sessions(entry)
            }
            .padding(.vertical, 10)
        } else {
            HStack(alignment: .top, spacing: 14) {
                dayLabel(entry)
                sessions(entry)
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func sessions(_ entry: DayEntry) -> some View {
        if entry.sessions.isEmpty {
            gapRow(entry.day)
        } else {
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(entry.sessions) { session in
                    SessionRow(session: session) {
                        editing = NightRef(id: session.id)
                    }
                    .contextMenu { actions(session) }
                }
                if entry.sessions.count > 1 {
                    Text("\(Fmt.duration(entry.total)) in all")
                        .font(.pickupCaption)
                        .monospacedDigit()
                        .foregroundStyle(Ink.dim)
                        .padding(.bottom, 8)
                }
            }
        }
    }

    private func dayLabel(_ entry: DayEntry) -> some View {
        VStack(spacing: 0) {
            Text(entry.day.formatted(.dateTime.day()))
                .font(.pickupValue)
                .monospacedDigit()
                .foregroundStyle(entry.sessions.isEmpty ? Ink.faded : Ink.text)
            Text(entry.day.formatted(.dateTime.weekday(.abbreviated)))
                .font(.pickupCaption)
                .foregroundStyle(Ink.faded)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(width: dayWidth)
        .frame(minHeight: Layout.minTarget)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
    }

    private func gapRow(_ day: Date) -> some View {
        Button {
            adding = NewSession(day: day, kind: .night)
        } label: {
            HStack(spacing: 8) {
                Text("Nothing recorded")
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.faded)
                Spacer(minLength: 0)
                Text("Add")
                    .font(.pickupLabel)
                    .foregroundStyle(Ink.accent)
            }
            .frame(minHeight: Layout.minTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Nothing recorded. Add a night")
    }

    @ViewBuilder
    private func actions(_ session: SleepSession) -> some View {
        if session.source != .manual, !session.reviewed {
            Button {
                store.markReviewed(session.id)
            } label: {
                Label("Looks right", systemImage: "checkmark")
            }
        }
        Button {
            editing = NightRef(id: session.id)
        } label: {
            Label("Adjust", systemImage: "slider.horizontal.3")
        }
        Button {
            adding = NewSession(day: session.day, kind: .nap)
        } label: {
            Label("Add a nap that day", systemImage: SessionKind.nap.symbol)
        }
        Button(role: .destructive) {
            store.delete(session.id)
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }
}
