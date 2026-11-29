import SwiftUI

struct LogView: View {
    @EnvironmentObject private var store: Store
    @State private var editing: NightRef?

    var body: some View {
        ZStack {
            NightSky()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.month) { group in
                        Text(group.month.formatted(.dateTime.month(.wide).year()))
                            .font(.system(size: 10, weight: .bold, design: .rounded))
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
                    .font(.system(size: 40, weight: .light))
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
                        .font(.system(size: 19, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Ink.text)
                    Text(night.day.formatted(.dateTime.weekday(.narrow)))
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Ink.faded)
                }
                .frame(width: 30)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Ink.surface)
                            .frame(height: 6)
                        Capsule()
                            .fill(night.hours < store.prefs.goalHours - 1.5 ? Glow.dawn : Glow.sleep)
                            .frame(
                                width: max(6, geo.size.width * fraction(night)),
                                height: 6
                            )
                    }
                    .frame(height: 6)
                }
                .frame(height: 6)

                Text(Fmt.compact(night.asleep))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
                    .frame(width: 46, alignment: .trailing)

                Image(systemName: night.source.symbol)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Ink.faded)
                    .frame(width: 12)
            }
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func fraction(_ night: SleepNight) -> CGFloat {
        let scale = max(store.prefs.goalHours + 1, 1)
        return CGFloat(min(1, night.hours / scale))
    }
}
