import Foundation

enum Fmt {
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        if h == 0 { return "\(m)m" }
        return "\(h)h \(String(format: "%02d", m))m"
    }

    static func compact(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 3600, (total % 3600) / 60)
    }

    static func hours(_ seconds: TimeInterval, digits: Int = 1) -> String {
        String(format: "%.\(digits)f", seconds / 3600)
    }

    static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func goal(_ hours: Double) -> String {
        let total = Int((hours * 60).rounded())
        let h = total / 60
        let m = total % 60
        return m == 0 ? "\(h)h" : "\(h)h \(String(format: "%02d", m))m"
    }

    static func signedHours(_ hours: Double) -> String {
        let sign = hours < 0 ? "−" : "+"
        return sign + String(format: "%.1f", abs(hours)) + "h"
    }
}

enum Stats {
    /// Nights whose wake day falls inside the trailing window, newest first.
    static func window(_ nights: [SleepNight], days: Int, now: Date = Date()) -> [SleepNight] {
        let cal = Calendar.current
        guard let start = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: now)) else {
            return nights
        }
        return nights.filter { $0.day >= start }
    }

    static func average(_ nights: [SleepNight]) -> TimeInterval {
        guard !nights.isEmpty else { return 0 }
        return nights.reduce(0) { $0 + $1.asleep } / Double(nights.count)
    }

    static func averageDate(_ dates: [Date]) -> Date? {
        guard !dates.isEmpty else { return nil }
        let minutes = dates.map(minuteOfNight)
        let mean = minutes.reduce(0, +) / Double(minutes.count)
        return date(minutesAfterSixPM: mean)
    }

    /// Minutes since 18:00, so a night is a single monotonic axis.
    static func minuteOfNight(_ date: Date) -> Double {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        let minutes = Double((c.hour ?? 0) * 60 + (c.minute ?? 0))
        var v = minutes - 18 * 60
        if v < 0 { v += 1440 }
        return v
    }

    static func date(minutesAfterSixPM minutes: Double) -> Date? {
        let cal = Calendar.current
        let base = cal.startOfDay(for: Date())
        return cal.date(byAdding: .minute, value: Int(minutes.rounded()) + 18 * 60, to: base)
    }

    /// Standard deviation of clock time, in minutes.
    static func spread(_ dates: [Date]) -> Double {
        guard dates.count > 1 else { return 0 }
        let values = dates.map(minuteOfNight)
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count - 1)
        return variance.squareRoot()
    }

    /// 1.0 = same sleep times every night, 0.0 = three hours of drift.
    static func regularity(_ nights: [SleepNight]) -> Double {
        let recent = Array(nights.prefix(14))
        guard recent.count >= 3 else { return 0 }
        let average = (spread(recent.map(\.bedtime)) + spread(recent.map(\.wake))) / 2
        return max(0, min(1, 1 - average / 180))
    }

    static func debt(_ nights: [SleepNight], goalHours: Double, days: Int) -> TimeInterval {
        let recent = Array(nights.prefix(days))
        guard !recent.isEmpty else { return 0 }
        let target = goalHours * 3600
        return recent.reduce(0) { $0 + max(0, target - $1.asleep) }
    }
}

struct Insight: Identifiable, Hashable {
    let id: String
    let symbol: String
    let value: String
    let label: String
}

enum Insights {
    static func build(_ nights: [SleepNight], goalHours: Double) -> [Insight] {
        let recent = Array(nights.prefix(30))
        var result: [Insight] = []

        let lateCutoff = 1 * 60.0  // 01:00
        let late = recent.filter { Stats.minuteOfNight($0.bedtime) > lateCutoff }
        let earlier = recent.filter { Stats.minuteOfNight($0.bedtime) <= lateCutoff }
        if late.count >= 4, earlier.count >= 4 {
            let delta = (Stats.average(late) - Stats.average(earlier)) / 3600
            if abs(delta) >= 0.4 {
                result.append(
                    Insight(
                        id: "late",
                        symbol: "clock.badge.exclamationmark.fill",
                        value: Fmt.signedHours(delta),
                        label: "after 01:00"
                    )
                )
            }
        }

        let calendar = Calendar.current
        let weekend = recent.filter {
            let weekday = calendar.component(.weekday, from: $0.day)
            return weekday == 1 || weekday == 7
        }
        let weekdays = recent.filter {
            let weekday = calendar.component(.weekday, from: $0.day)
            return weekday != 1 && weekday != 7
        }
        if weekend.count >= 3, weekdays.count >= 3 {
            let delta = (Stats.average(weekend) - Stats.average(weekdays)) / 3600
            if abs(delta) >= 0.4 {
                result.append(
                    Insight(
                        id: "weekend",
                        symbol: "calendar",
                        value: Fmt.signedHours(delta),
                        label: "on weekends"
                    )
                )
            }
        }

        let debt = Stats.debt(nights, goalHours: goalHours, days: 7)
        if debt >= 2 * 3600 {
            result.append(
                Insight(
                    id: "debt",
                    symbol: "arrow.down.circle.fill",
                    value: Fmt.hours(debt),
                    label: "hours owed"
                )
            )
        }

        let best = recent.max { $0.asleep < $1.asleep }
        if let best, best.asleep >= TimeInterval(goalHours) * 3600, recent.count >= 5 {
            result.append(
                Insight(
                    id: "best",
                    symbol: "sparkles",
                    value: Fmt.compact(best.asleep),
                    label: best.day.formatted(.dateTime.weekday(.abbreviated))
                )
            )
        }

        return Array(result.prefix(3))
    }
}
