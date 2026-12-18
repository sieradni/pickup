import SwiftUI

struct LogView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var sheet: LogSheet?
    @State private var cleaning = false

    private enum LogSheet: Identifiable {
        case edit(UUID)
        case create(Date, SessionKind)

        var id: String {
            switch self {
            case .edit(let id): return id.uuidString
            case .create(let day, let kind): return "new-\(kind.rawValue)-\(day.timeIntervalSince1970)"
            }
        }
    }

    private struct DayEntry: Identifiable {
        let day: Date
        let sessions: [SleepSession]

        var id: String { String(day.timeIntervalSince1970) }

        var total: TimeInterval { sessions.reduce(0) { $0 + $1.asleep } }
    }

    private struct MonthGroup: Identifiable {
        let month: Date
        let entries: [DayEntry]
        var id: String { String(month.timeIntervalSince1970) }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            NightSky()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header
                    detectedBar
                    if store.sessions.isEmpty {
                        EmptyCard(
                            symbol: "moon.stars.fill",
                            title: "No sleep yet",
                            message: "Nights and naps appear here as the phone is put down and picked up. A night you remember can be typed in, and the editor's wake day reaches back to any date.",
                            actionTitle: "Add a session",
                            action: add
                        )
                        .padding(.top, 18)
                    } else {
                        ForEach(groups) { group in
                            Text(group.month.formatted(.dateTime.month(.wide).year()))
                                .font(.pickupMicro)
                                .tracking(1.6)
                                .foregroundStyle(Ink.faded)
                                .padding(.top, 22)
                                .padding(.bottom, 6)

                            ForEach(group.entries) { entry in
                                entryRows(entry)
                                Rectangle()
                                    .fill(Ink.line)
                                    .frame(height: 1)
                            }
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)

            if let label = store.undoLabel {
                UndoBanner(label: label) { store.undoLastChange() }
            }
        }
        .sheet(item: $sheet) { selection in
            switch selection {
            case .edit(let id):
                NightSheet(nightID: id)
                    .environmentObject(store)
            case .create(let day, let kind):
                NightSheet(nightID: nil, day: day, kind: kind)
                    .environmentObject(store)
            }
        }
    }

    /// Auto-detected sessions are easy to clear in one action: a week of eager
    /// naps should not need a week of taps.
    @ViewBuilder
    private var detectedBar: some View {
        let count = store.detected().count
        if count > 0 {
            HStack(spacing: 10) {
                Image(systemName: "wand.and.stars")
                    .font(.pickupMicro)
                    .foregroundStyle(Ink.faded)
                Text(count == 1 ? "1 session detected by the app" : "\(count) sessions detected by the app")
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button("Clean up") { cleaning = true }
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.accent)
                    .frame(minHeight: Layout.minTarget)
            }
            .padding(.top, 6)
            .confirmationDialog(
                "Clean up detected sessions",
                isPresented: $cleaning,
                titleVisibility: .visible
            ) {
                let naps = store.detected(kind: .nap).count
                if naps > 0 {
                    Button(napLabel(naps), role: .destructive) {
                        store.deleteDetected(kind: .nap)
                    }
                }
                Button(allLabel(count), role: .destructive) {
                    store.deleteDetected()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Only sessions the app recorded itself are removed. Sessions you typed in, and ones from Apple Health, are kept. Removed times are not detected again, and Undo brings them back for a few seconds.")
            }
        }
    }

    private func napLabel(_ count: Int) -> String {
        count == 1 ? "Remove 1 detected nap" : "Remove \(count) detected naps"
    }

    private func allLabel(_ count: Int) -> String {
        count == 1 ? "Remove 1 detected session" : "Remove all \(count) detected sessions"
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Log")
                    .font(.pickupTitle)
                    .foregroundStyle(Ink.text)
                Text(summary)
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
            }
            Spacer()
            IconButton(symbol: "plus", label: "Add a session", action: add)
        }
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private var summary: String {
        guard !store.sessions.isEmpty else { return "no sessions yet" }
        let nights = Stats.nightSessions(store.sessions).count
        let naps = Stats.napSessions(store.sessions).count
        return "\(nights) nights · \(naps) naps"
    }

    private var groups: [MonthGroup] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: store.now)
        let floor = calendar.date(byAdding: .day, value: -29, to: today) ?? today

        // The last 30 days are enumerated so a day with no sleep at all is a
        // row you can enter, not an absence you have to hunt for.
        let byDay = Dictionary(
            uniqueKeysWithValues: SleepDays.group(store.sessions).map { ($0.day, $0.sessions) }
        )
        var entries = Stats.days(30, now: store.now).map { day in
            DayEntry(day: day, sessions: byDay[day] ?? [])
        }
        entries += byDay.keys
            .filter { $0 < floor }
            .map { DayEntry(day: $0, sessions: byDay[$0] ?? []) }

        var buckets: [Date: [DayEntry]] = [:]
        for entry in entries {
            let parts = calendar.dateComponents([.year, .month], from: entry.day)
            guard let month = calendar.date(from: parts) else { continue }
            buckets[month, default: []].append(entry)
        }
        return buckets.keys.sorted(by: >).map { key in
            MonthGroup(month: key, entries: (buckets[key] ?? []).sorted { $0.day > $1.day })
        }
    }

    @ViewBuilder
    private func entryRows(_ entry: DayEntry) -> some View {
        if entry.sessions.isEmpty {
            gapRow(entry.day)
        } else {
            VStack(spacing: 0) {
                ForEach(entry.sessions.indices, id: \.self) { index in
                    sessionRow(
                        entry.sessions[index],
                        day: entry.day,
                        first: index == 0
                    )
                }
                addRow(entry.day, total: entry.total, multiple: entry.sessions.count > 1)
            }
        }
    }

    private func sessionRow(
        _ session: SleepSession,
        day: Date,
        first: Bool
    ) -> some View {
        Button {
            sheet = .edit(session.id)
        } label: {
            HStack(spacing: 12) {
                VStack(spacing: 0) {
                    if first {
                        Text(day.formatted(.dateTime.day()))
                            .font(.pickupValue)
                            .monospacedDigit()
                            .foregroundStyle(Ink.text)
                        Text(day.formatted(.dateTime.weekday(.narrow)))
                            .font(.pickupMicro)
                            .foregroundStyle(Ink.faded)
                    }
                }
                .frame(minWidth: 30)

                HStack(spacing: 6) {
                    Image(systemName: session.kind.symbol)
                        .font(.pickupMicro)
                        .foregroundStyle(session.kind == .nap ? SleepTint.nap : Ink.dim)
                    Text(Fmt.span(session.bedtime, session.wake))
                        .font(.pickupFootnote)
                        .monospacedDigit()
                        .foregroundStyle(Ink.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if session.source != .manual {
                        Text(session.source.tag)
                            .font(.pickupMicro)
                            .foregroundStyle(Ink.faded)
                    }
                }

                if !typeSize.isAccessibilitySize {
                    bar(session)
                }

                Text(Fmt.duration(session.asleep))
                    .font(.pickupFootnote)
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(minWidth: 52, alignment: .trailing)

                if !typeSize.isAccessibilitySize {
                    HStack(spacing: 6) {
                        if !session.note.isEmpty {
                            Image(systemName: "note.text")
                        }
                        Image(systemName: session.source.symbol)
                    }
                    .font(.pickupMicro)
                    .foregroundStyle(Ink.faded)
                    .frame(minWidth: 26)
                }
            }
            .padding(.vertical, 6)
            .frame(minHeight: Layout.minTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(rowLabel(session))
    }

    /// The row as one sentence for a screen reader, so kind, source, awake
    /// time and notes are not lost behind icons.
    private func rowLabel(_ session: SleepSession) -> String {
        var parts = [
            session.kind == .nap ? "Nap" : "Night",
            Fmt.span(session.bedtime, session.wake),
            "\(Fmt.duration(session.asleep)) asleep"
        ]
        if session.awake >= 10 * 60 { parts.append("\(Fmt.duration(session.awake)) awake") }
        switch session.source {
        case .pickup: parts.append("detected by the app")
        case .health: parts.append("from Apple Health")
        case .manual: parts.append("typed in by you")
        }
        if !session.note.isEmpty { parts.append("has a note") }
        return parts.joined(separator: ", ")
    }

    private func gapRow(_ day: Date) -> some View {
        Button {
            sheet = .create(day, .night)
        } label: {
            HStack(spacing: 14) {
                dayLabel(day, tint: Ink.faded)

                Text("No sleep")
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.faded)

                Spacer(minLength: 0)

                HStack(spacing: 6) {
                    Image(systemName: "plus")
                    Text("Add")
                }
                .font(.pickupCaption)
                .foregroundStyle(Ink.dim)
            }
            .padding(.vertical, 6)
            .frame(minHeight: Layout.minTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// A second session on a day is usually a nap, so both are one tap away.
    private func addRow(_ day: Date, total: TimeInterval, multiple: Bool) -> some View {
        Menu {
            Button("Add a nap") { sheet = .create(day, .nap) }
            Button("Add a night") { sheet = .create(day, .night) }
        } label: {
            HStack(spacing: 14) {
                Color.clear.frame(width: 30, height: 1)

                HStack(spacing: 6) {
                    Image(systemName: "plus")
                    Text("Add another")
                }
                .font(.pickupCaption)
                .foregroundStyle(Ink.faded)

                Spacer(minLength: 0)

                if multiple {
                    Text("\(Fmt.duration(total)) total")
                        .font(.pickupMicro)
                        .monospacedDigit()
                        .foregroundStyle(Ink.faded)
                }
            }
            .padding(.vertical, 4)
            .frame(minHeight: Layout.minTarget)
            .contentShape(Rectangle())
        }
    }

    private func dayLabel(_ day: Date, tint: Color) -> some View {
        VStack(spacing: 0) {
            Text(day.formatted(.dateTime.day()))
                .font(.pickupValue)
                .monospacedDigit()
                .foregroundStyle(tint)
            Text(day.formatted(.dateTime.weekday(.narrow)))
                .font(.pickupMicro)
                .foregroundStyle(Ink.faded)
        }
        .frame(minWidth: 30)
    }

    private func bar(_ session: SleepSession) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Ink.surface)
                    .frame(height: 6)
                Capsule()
                    .fill(session.hours < store.prefs.goalHours - 1.5 ? Glow.dawn : Glow.sleep)
                    .frame(width: max(6, geo.size.width * fraction(session)), height: 6)
            }
            .frame(height: 6)
        }
        .frame(height: 6)
    }

    private func fraction(_ session: SleepSession) -> CGFloat {
        let scale = max(store.prefs.goalHours + 1, 1)
        return CGFloat(min(1, session.hours / scale))
    }

    // MARK: - Actions

    /// The + button offers last night when it is missing, since that is the gap
    /// most often typed in, and otherwise opens today.
    private func add() {
        let calendar = Calendar.current
        let yesterday = calendar.date(
            byAdding: .day,
            value: -1,
            to: calendar.startOfDay(for: store.now)
        )
        let missing = store.missingDays(back: 30)
        let day = missing.first { candidate in
            guard let yesterday else { return false }
            return calendar.isDate(candidate, inSameDayAs: yesterday)
        } ?? store.now
        sheet = .create(day, .night)
    }

}
