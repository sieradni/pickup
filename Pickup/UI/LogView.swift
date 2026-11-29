import SwiftUI

struct LogView: View {
    @EnvironmentObject private var store: Store
    @State private var editing: NightRef?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ZStack {
            NightSky()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.month) { group in
                        Text(group.month.formatted(.dateTime.month(.wide).year()))
                            .font(.pickupMicro)
                            .tracking(1.6)
                            .foregroundStyle(Ink.faded)
                            .padding(.top, 22)
                            .padding(.bottom, 6)

                        ForEach(group.nights) { night in
                            row(night)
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

            if store.nights.isEmpty {
                Image(systemName: "moon.stars.fill")
                    .font(.system(.largeTitle, design: .rounded, weight: .light))
                    .foregroundStyle(Ink.surface)
            }
        }
        .sheet(item: $editing) { ref in
            NightSheet(nightID: ref.id).environmentObject(store)
        }
    }

    private struct MonthGroup {
        let month: Date
        let nights: [SleepNight]
    }

    private var groups: [MonthGroup] {
        let calendar = Calendar.current
        var buckets: [Date: [SleepNight]] = [:]
        for night in store.nights {
            let parts = calendar.dateComponents([.year, .month], from: night.day)
            guard let month = calendar.date(from: parts) else { continue }
            buckets[month, default: []].append(night)
        }
        return buckets.keys.sorted(by: >).map { key in
            MonthGroup(month: key, nights: (buckets[key] ?? []).sorted { $0.day > $1.day })
        }
    }

    private func row(_ night: SleepNight) -> some View {
        Button {
            editing = NightRef(id: night.id)
        } label: {
            HStack(spacing: 14) {
                VStack(spacing: 0) {
                    Text(night.day.formatted(.dateTime.day()))
                        .font(.pickupValue)
                        .monospacedDigit()
                        .foregroundStyle(Ink.text)
                    Text(night.day.formatted(.dateTime.weekday(.narrow)))
                        .font(.pickupMicro)
                        .foregroundStyle(Ink.faded)
                }
                .frame(minWidth: 30)

                if !typeSize.isAccessibilitySize {
                    bar(night)
                }

                Text(Fmt.compact(night.asleep))
                    .font(.pickupFootnote)
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
                    .frame(minWidth: 46, alignment: .trailing)

                if !typeSize.isAccessibilitySize {
                    Image(systemName: night.source.symbol)
                        .font(.pickupMicro)
                        .foregroundStyle(Ink.faded)
                        .frame(width: 12)
                }
            }
            .padding(.vertical, 6)
            .frame(minHeight: Layout.minTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
}
