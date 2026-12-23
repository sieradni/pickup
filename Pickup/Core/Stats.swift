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

    static func span(_ start: Date, _ end: Date) -> String {
        "\(clock(start))–\(clock(end))"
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
    /// Sessions whose wake day falls inside the trailing window, newest first.
    static func window(_ sessions: [SleepSession], days: Int, now: Date = Date()) -> [SleepSession] {
        let cal = Calendar.current
        guard let start = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: now)) else {
            return sessions
        }
        return sessions.filter { $0.day >= start }
    }

    static func average(_ sessions: [SleepSession]) -> TimeInterval {
        guard !sessions.isEmpty else { return 0 }
        return sessions.reduce(0) { $0 + $1.asleep } / Double(sessions.count)
    }

    /// Wake days inside the trailing window, newest first, with their sessions
    /// folded into one total. This is what a day of sleep actually was.
    static func dayTotals(_ sessions: [SleepSession], days span: Int, now: Date = Date()) -> [SleepDay] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        guard let start = cal.date(byAdding: .day, value: -(span - 1), to: today) else {
            return SleepDays.group(sessions)
        }
        return SleepDays.group(sessions).filter { $0.day >= start && $0.day <= today }
    }

    /// Mean sleep per day, naps included, which is the number a goal is about.
    static func dailyAverage(_ sessions: [SleepSession], days span: Int, now: Date = Date()) -> TimeInterval {
        let totals = dayTotals(sessions, days: span, now: now)
        guard !totals.isEmpty else { return 0 }
        return totals.reduce(0) { $0 + $1.asleep } / Double(totals.count)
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

    /// Median clock time, which one odd night cannot drag around.
    static func medianDate(_ dates: [Date]) -> Date? {
        guard !dates.isEmpty else { return nil }
        let values = dates.map(minuteOfNight).sorted()
        let middle = values.count / 2
        let value = values.count % 2 == 0 ? (values[middle - 1] + values[middle]) / 2 : values[middle]
        return date(minutesAfterSixPM: value)
    }

    /// The wake time this pattern keeps returning to; the probe aims at it.
    /// Naps are left out: an afternoon nap is not a wake the night follows.
    static func typicalWake(_ sessions: [SleepSession], sample: Int = 14) -> Date? {
        let nights = sessions.filter { $0.kind == .night }
        return medianDate(Array(nights.prefix(sample)).map(\.wake))
    }

    /// The usual bedtime, once there are enough nights to have one.
    static func typicalBedtime(_ sessions: [SleepSession], sample: Int = 14) -> Date? {
        let nights = sessions.filter { $0.kind == .night }
        guard nights.count >= 3 else { return nil }
        return medianDate(Array(nights.prefix(sample)).map(\.bedtime))
    }

    static func nightSessions(_ sessions: [SleepSession]) -> [SleepSession] {
        sessions.filter { $0.kind == .night }
    }

    static func napSessions(_ sessions: [SleepSession]) -> [SleepSession] {
        sessions.filter { $0.kind == .nap }
    }

    /// Sleep Regularity Index (Phillips et al. 2017): of the 5-minute epochs in
    /// the window, how often the sleep/wake state matches the same clock time
    /// 24 hours earlier. 100 is an identical day and 0 is chance; below chance
    /// would read as nonsense on screen, so the result is clamped at zero.
    /// Unlike a bedtime deviation it does not assume a night shape, so split
    /// sleeps, naps and shifted schedules still score.
    static func sri(_ sessions: [SleepSession], days span: Int = 14, now: Date = Date()) -> Double? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        guard let first = calendar.date(byAdding: .day, value: -(span - 1), to: today) else { return nil }

        let perDay = 288
        let total = span * perDay
        var asleep = [Bool](repeating: false, count: total)
        var recorded = [Bool](repeating: false, count: span + 1)

        for session in sessions where session.wake > first {
            let offset = calendar.dateComponents([.day], from: first, to: session.day).day ?? -1
            guard offset >= 0, offset <= span else { continue }
            // A day's evening is only measured when a night ended it; a nap on
            // its own says nothing about the hours after it.
            if session.kind == .night { recorded[offset] = true }
            guard offset < span else { continue }

            mark(&asleep, total, first, session.bedtime, session.bedtime.addingTimeInterval(session.asleep), true)
            for stage in session.stages where stage.kind == .awake {
                mark(&asleep, total, first, stage.start, stage.end, false)
            }
        }

        // A day is only known end to end when the night that ended it and the
        // night that followed it are both on record. Without the second, its
        // evening is unmeasured rather than awake, and reading it as awake
        // would score every night a couple of hours too low.
        var covered = [Bool](repeating: false, count: span)
        for offset in 0..<span {
            covered[offset] = recorded[offset] && recorded[offset + 1]
        }

        var matches = 0
        var pairs = 0
        for block in 0..<(span - 1) where covered[block] && covered[block + 1] {
            let base = block * perDay
            for index in base..<(base + perDay) {
                pairs += 1
                if asleep[index] == asleep[index + perDay] { matches += 1 }
            }
        }
        guard pairs >= perDay else { return nil }
        return max(0, 2 * Double(matches) / Double(pairs) * 100 - 100)
    }

    private static func mark(_ flags: inout [Bool], _ total: Int, _ first: Date, _ start: Date, _ end: Date, _ value: Bool) {
        let from = max(0, Int((start.timeIntervalSince(first) / 300).rounded(.down)))
        let to = min(total, Int((end.timeIntervalSince(first) / 300).rounded(.up)))
        guard from < to else { return }
        for index in from..<to { flags[index] = value }
    }

    /// The trailing wake days, oldest first.
    static func days(_ span: Int, now: Date = Date()) -> [Date] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        return (0..<max(0, span)).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today)
        }
    }

    /// Share of the trailing days that carry a night at all, so a gap left by a
    /// missing manual entry reads as missing rather than as a short night. A
    /// day with only naps is not a logged night.
    static func coverage(_ sessions: [SleepSession], days span: Int, now: Date = Date()) -> Double? {
        let window = days(span, now: now)
        guard !window.isEmpty else { return nil }
        let calendar = Calendar.current
        let recorded = Set(
            sessions
                .filter { $0.kind == .night }
                .map { calendar.startOfDay(for: $0.day) }
        )
        let hits = window.reduce(0) { $0 + (recorded.contains(calendar.startOfDay(for: $1)) ? 1 : 0) }
        return Double(hits) / Double(window.count)
    }

    /// Time asleep over time in bed, which only differs from 100% when a session
    /// had its window and its sleep entered separately.
    static func efficiency(_ sessions: [SleepSession]) -> Double? {
        let window = sessions.reduce(0.0) { $0 + $1.window }
        guard window > 0 else { return nil }
        let asleep = sessions.reduce(0.0) { $0 + $1.asleep }
        return min(1, max(0, asleep / window))
    }

    /// Hours owed against the goal, counted per day so a nap pays part of the
    /// day back instead of being ignored.
    static func debt(
        _ sessions: [SleepSession],
        goalHours: Double,
        days: Int,
        now: Date = Date()
    ) -> TimeInterval {
        let totals = dayTotals(sessions, days: days, now: now)
        guard !totals.isEmpty else { return 0 }
        let target = goalHours * 3600
        return totals.reduce(0) { $0 + max(0, target - $1.asleep) }
    }

    /// Averaged shape of the nights that carry stage samples. Naps are left
    /// out: a doze is not a night's architecture.
    static func shape(_ sessions: [SleepSession]) -> ShapeSummary? {
        let shapes = sessions
            .filter { $0.kind == .night }
            .compactMap { NightShape($0) }
        guard !shapes.isEmpty else { return nil }
        let count = Double(shapes.count)
        return ShapeSummary(
            onset: shapes.reduce(0) { $0 + $1.onset } / count,
            wakings: shapes.reduce(0) { $0 + Double($1.wakings) } / count,
            deep: shapes.reduce(0) { $0 + $1.deep } / count
        )
    }
}

/// The clock axis the Trends timeline is drawn on: 18:00 at the top, running to
/// noon, or right round to 18:00 when something was slept in the afternoon. A
/// nap at 14:00 has to be drawn at 14:00, not pushed up against the edge.
struct TimelineScale: Equatable, Sendable {
    static let anchor: Double = 18

    let hours: Double

    init(_ sessions: [SleepSession]) {
        let latest = sessions.map { Self.start($0) + $0.window / 3600 }.max() ?? 0
        hours = latest > 18 ? 24 : 18
    }

    private static func start(_ session: SleepSession) -> Double {
        Stats.minuteOfNight(session.bedtime) / 60
    }

    /// Where a session sits, in hours from the top.
    func span(_ session: SleepSession) -> (from: Double, to: Double) {
        let from = min(Self.start(session), hours)
        return (from, min(hours, from + session.window / 3600))
    }

    /// The hour on the clock this far down the axis.
    static func clock(_ offset: Double) -> Int {
        Int((anchor + offset).truncatingRemainder(dividingBy: 24))
    }
}

/// How the app came by a session, in words. A time that was measured and one
/// that was guessed must not look the same.
enum Provenance {
    static func explain(_ session: SleepSession) -> String {
        let bed = Fmt.clock(session.bedtime)
        let wake = Fmt.clock(session.wake)
        switch session.source {
        case .health:
            return "From Apple Health."
        case .manual:
            return "Entered by you."
        case .pickup:
            switch session.basis {
            case .motion:
                return "Your phone lay still from \(bed) and was picked up at \(wake)."
            case .marked:
                return "You pressed Going to sleep at \(bed), and your phone was picked up at \(wake)."
            case .estimate:
                return "Nothing showed when you got up, so the wake is your usual time."
            case .use, nil:
                return "Worked out from when you used this app, so the times may be off."
            }
        }
    }

    /// The same in a word or two, for a row.
    static func short(_ session: SleepSession) -> String {
        switch session.source {
        case .health: return "Apple Health"
        case .manual: return "Entered by you"
        case .pickup: return session.basis == .estimate ? "Estimated" : "Detected"
        }
    }

    /// The second line of a row: kind, origin, and what else is worth knowing.
    static func detail(_ session: SleepSession) -> String {
        var parts = [session.kind.title, short(session)]
        if session.awake >= 10 * 60 { parts.append("\(Fmt.duration(session.awake)) awake") }
        if !session.note.isEmpty { parts.append("Note") }
        return parts.joined(separator: " · ")
    }

    /// "12 nights and 1 nap", leaving out what there is none of.
    static func count(_ sessions: [SleepSession]) -> String {
        let nights = Stats.nightSessions(sessions).count
        let naps = Stats.napSessions(sessions).count
        var parts: [String] = []
        if nights > 0 || naps == 0 { parts.append("\(nights) night\(nights == 1 ? "" : "s")") }
        if naps > 0 { parts.append("\(naps) nap\(naps == 1 ? "" : "s")") }
        return parts.joined(separator: " and ")
    }

    /// The whole row as one sentence for a screen reader.
    static func spoken(_ session: SleepSession) -> String {
        var parts = [
            session.kind.title,
            Fmt.span(session.bedtime, session.wake),
            "\(Fmt.duration(session.asleep)) asleep"
        ]
        if session.awake >= 10 * 60 { parts.append("\(Fmt.duration(session.awake)) awake") }
        parts.append(short(session))
        if !session.note.isEmpty { parts.append("has a note") }
        return parts.joined(separator: ", ")
    }
}

/// What the stage samples say about the shape of one night.
struct NightShape {
    /// Time from bed to the first sleep stage.
    var onset: TimeInterval
    var wakings: Int
    /// Share of sleep spent in deep sleep.
    var deep: Double

    init?(_ night: SleepSession) {
        let stages = night.stages.filter { $0.duration >= 60 }
        let sleep = stages.filter { $0.kind != .awake }
        guard let onsetDate = sleep.map(\.start).min() else { return nil }

        var asleep: TimeInterval = 0
        var deep: TimeInterval = 0
        var wakings = 0

        for stage in stages {
            switch stage.kind {
            case .awake:
                // A five minute awakening, not a midnight blink.
                if stage.start >= onsetDate, stage.duration >= 5 * 60 { wakings += 1 }
            case .deep, .rem, .core, .unspecified:
                asleep += stage.duration
                if stage.kind == .deep { deep += stage.duration }
            }
        }
        guard asleep > 0 else { return nil }

        self.onset = max(0, onsetDate.timeIntervalSince(night.bedtime))
        self.wakings = wakings
        self.deep = deep / asleep
    }
}

struct ShapeSummary {
    var onset: TimeInterval
    var wakings: Double
    var deep: Double
}

struct Insight: Identifiable, Hashable {
    let id: String
    let symbol: String
    let value: String
    let label: String
    /// The finding as a sentence, which is what the screen shows.
    let text: String
}

enum Insights {
    static func build(_ sessions: [SleepSession], goalHours: Double, now: Date = Date()) -> [Insight] {
        let recent = Array(Stats.nightSessions(sessions).prefix(30))
        var result: [Insight] = []

        let lateCutoff = 7 * 60.0  // 01:00, counted from 18:00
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
                        label: "after 01:00",
                        text: "You sleep \(Fmt.duration(abs(delta) * 3600)) \(delta < 0 ? "less" : "more") when you go to bed after 1 in the morning."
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
                        label: "on weekends",
                        text: "You sleep \(Fmt.duration(abs(delta) * 3600)) \(delta < 0 ? "less" : "more") on weekends than on weekdays."
                    )
                )
            }
        }

        let debt = Stats.debt(sessions, goalHours: goalHours, days: 7, now: now)
        if debt >= 2 * 3600 {
            result.append(
                Insight(
                    id: "debt",
                    symbol: "arrow.down.circle.fill",
                    value: Fmt.hours(debt),
                    label: "hours owed",
                    text: "The short days of this week add up to \(Fmt.duration(debt)) under your goal."
                )
            )
        }

        let totals = Stats.dayTotals(sessions, days: 30, now: now)
        let best = totals.max { $0.asleep < $1.asleep }
        if let best, best.asleep >= TimeInterval(goalHours) * 3600, totals.count >= 5 {
            result.append(
                Insight(
                    id: "best",
                    symbol: "sparkles",
                    value: Fmt.compact(best.asleep),
                    label: best.day.formatted(.dateTime.weekday(.abbreviated)),
                    text: "Your longest day of sleep this month was \(Fmt.duration(best.asleep)), on \(best.day.formatted(.dateTime.weekday(.wide).day().month(.wide)))."
                )
            )
        }

        let naps = Stats.napSessions(Stats.window(sessions, days: 7, now: now))
        if !naps.isEmpty {
            let daily = naps.reduce(0) { $0 + $1.asleep } / 7
            if daily >= 10 * 60 {
                result.append(
                    Insight(
                        id: "naps",
                        symbol: "sun.horizon.fill",
                        value: Fmt.duration(daily),
                        label: "naps a day",
                        text: "Naps added \(Fmt.duration(daily)) a day this week."
                    )
                )
            }
        }

        if recent.count >= 9 {
            let newest = recent.prefix(3).map { Stats.minuteOfNight($0.bedtime) }
            let older = recent.prefix(9).suffix(3).map { Stats.minuteOfNight($0.bedtime) }
            let shift = newest.reduce(0, +) / 3.0 - older.reduce(0, +) / 3.0
            if abs(shift) >= 45 {
                result.append(
                    Insight(
                        id: "drift",
                        symbol: shift > 0 ? "arrow.right.circle.fill" : "arrow.left.circle.fill",
                        value: Fmt.signedHours(shift / 60),
                        label: shift > 0 ? "later" : "earlier",
                        text: "Your last three bedtimes were \(Fmt.duration(abs(shift) * 60)) \(shift > 0 ? "later" : "earlier") than a week ago."
                    )
                )
            }
        }

        return Array(result.prefix(4))
    }
}
