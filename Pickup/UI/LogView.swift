import SwiftUI

struct LogView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var sheet: LogSheet?
    @State private var deleted: SleepNight?
    @State private var undoWork: Task<Void, Never>?

    private enum LogSheet: Identifiable {
        case edit(UUID)
        case create(Date)

        var id: String {
            switch self {
            case .edit(let id): return id.uuidString
            case .create(let day): return "new-\(day.timeIntervalSince1970)"
            }
        }
    }

    private struct DayRow: Identifiable {
        let day: Date
        let night: SleepNight?
        var id: String { "\(day.timeIntervalSince1970)-\(night?.id.uuidString ?? "gap")" }
    }

    private struct MonthGroup: Identifiable {
        let month: Date
        let rows: [DayRow]
        var id: String { String(month.timeIntervalSince1970) }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            NightSky()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header
                    if store.nights.isEmpty {
                        emptyState
                    }
                    ForEach(groups) { group in
                        Text(group.month.formatted(.dateTime.month(.wide).year()))
                            .font(.pickupMicro)
                            .tracking(1.6)
                            .foregroundStyle(Ink.faded)
                            .padding(.top, 22)
                            .padding(.bottom, 6)

                        ForEach(group.rows) { row in
                            if let night = row.night {
                                nightRow(night)
                            } else {
                                gapRow(row.day)
                            }
                            Rectangle()
                                .fill(Ink.line)
                                .frame(height: 1)
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)

            if let deleted {
                undoBanner(deleted)
            }
        }
        .sheet(item: $sheet) { selection in
            switch selection {
            case .edit(let id):
                NightSheet(nightID: id, onDelete: deletedNight)
                    .environmentObject(store)
            case .create(let day):
                NightSheet(nightID: nil, day: day)
                    .environmentObject(store)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Log")
                    .font(.pickupTitle)
                    .foregroundStyle(Ink.text)
                Text(store.nights.isEmpty ? "no nights yet" : "\(store.nights.count) nights")
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
            }
            Spacer()
            IconButton(symbol: "plus", action: add)
        }
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "moon.stars.fill")
                .font(.system(.largeTitle, design: .rounded, weight: .light))
                .foregroundStyle(Ink.surface)
            Text("No nights yet")
                .font(.pickupLabel)
                .foregroundStyle(Ink.text)
            Text("Nights appear here as the phone is put down and picked up. A night you remember can be typed in instead.")
                .font(.pickupCaption)
                .foregroundStyle(Ink.dim)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: add) {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                    Text("Add a night")
                }
                .font(.pickupHeadline)
                .foregroundStyle(Ink.onAccent)
                .frame(maxWidth: .infinity)
                .frame(minHeight: Layout.rowHeight)
                .background(Glow.sleep, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .card()
        .padding(.top, 18)
    }

    private var groups: [MonthGroup] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: store.now)
        let floor = calendar.date(byAdding: .day, value: -29, to: today) ?? today

        // The last 30 days are enumerated so a night with no data at all is a
        // row you can enter, not an absence you have to hunt for.
        var rows = Stats.days(30, now: store.now).map { day in
            DayRow(day: day, night: store.night(for: day))
        }
        rows += store.nights
            .filter { $0.day < floor }
            .map { DayRow(day: $0.day, night: $0) }

        var buckets: [Date: [DayRow]] = [:]
        for row in rows {
            let parts = calendar.dateComponents([.year, .month], from: row.day)
            guard let month = calendar.date(from: parts) else { continue }
            buckets[month, default: []].append(row)
        }
        return buckets.keys.sorted(by: >).map { key in
            MonthGroup(month: key, rows: (buckets[key] ?? []).sorted { $0.day > $1.day })
        }
    }

    private func nightRow(_ night: SleepNight) -> some View {
        Button {
            sheet = .edit(night.id)
        } label: {
            HStack(spacing: 14) {
                dayLabel(night.day, tint: Ink.text)

                if !typeSize.isAccessibilitySize {
                    bar(night)
                }

                Text(Fmt.compact(night.asleep))
                    .font(.pickupFootnote)
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
                    .frame(minWidth: 46, alignment: .trailing)

                if !typeSize.isAccessibilitySize {
                    HStack(spacing: 6) {
                        if !night.note.isEmpty {
                            Image(systemName: "note.text")
                        }
                        Image(systemName: night.source.symbol)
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
    }

    private func gapRow(_ day: Date) -> some View {
        Button {
            sheet = .create(day)
        } label: {
            HStack(spacing: 14) {
                dayLabel(day, tint: Ink.faded)

                Text("No night")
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

    private func bar(_ night: SleepNight) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Ink.surface)
                    .frame(height: 6)
                Capsule()
                    .fill(night.hours < store.prefs.goalHours - 1.5 ? Glow.dawn : Glow.sleep)
                    .frame(width: max(6, geo.size.width * fraction(night)), height: 6)
            }
            .frame(height: 6)
        }
        .frame(height: 6)
    }

    private func fraction(_ night: SleepNight) -> CGFloat {
        let scale = max(store.prefs.goalHours + 1, 1)
        return CGFloat(min(1, night.hours / scale))
    }

    private func undoBanner(_ night: SleepNight) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "trash")
                .font(.pickupCaption)
                .foregroundStyle(Ink.dim)
            Text("Night deleted")
                .font(.pickupFootnote)
                .foregroundStyle(Ink.text)
            Spacer(minLength: 0)
            Button("Undo") {
                store.restore(night)
                clearUndo()
            }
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

    // MARK: - Actions

    /// The + button offers last night when it is missing, since that is the gap
    /// most often typed in, and otherwise opens tonight.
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
        sheet = .create(day)
    }

    private func deletedNight(_ night: SleepNight) {
        deleted = night
        undoWork?.cancel()
        undoWork = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6 * 1_000_000_000)
            if !Task.isCancelled { deleted = nil }
        }
    }

    private func clearUndo() {
        undoWork?.cancel()
        undoWork = nil
        deleted = nil
    }
}
