import Foundation

/// Where a suggested window came from, so a screen can say why it is offering
/// it instead of presenting a number with no reason behind it.
enum SuggestionBasis: Equatable, Sendable {
    case history(nights: Int)
    case recent(day: Date)
    case phone
    case goal(hours: Double)
    /// Nothing learned yet and nothing running, so the day's default slot.
    case standard
}

/// A sleep window the app would propose: the night or nap a day is most likely
/// missing. Nothing is written until someone accepts it, so a wrong guess costs
/// one tap and no stored data.
struct SleepSuggestion: Equatable, Identifiable, Sendable {
    var kind: SessionKind
    var bedtime: Date
    var wake: Date
    var basis: SuggestionBasis
    var label: String
    var reason: String

    var id: String {
        "\(kind.rawValue)-\(Int(bedtime.timeIntervalSince1970))-\(Int(wake.timeIntervalSince1970))"
    }

    var window: TimeInterval { max(0, wake.timeIntervalSince(bedtime)) }
}

/// Turns the sessions already on disk into a starting point for a new one.
///
/// Every candidate is arithmetic over recorded sessions plus the two facts the
/// store keeps about the phone (a running bedtime, the last time it was used),
/// so the rules can be checked with fixed inputs and a guess never depends on a
/// device query finishing first.
enum SleepSuggestions {
    /// How many recent sessions the guess is drawn from.
    static let sample = 14
    /// Times are offered on this grid, so a guess never reads 23:07.
    static let step: TimeInterval = 5 * 60
    /// A night is at least the length that stops being a nap.
    static let shortestNight: TimeInterval = SessionKind.napCeiling
    /// Longer than this and one of the times is wrong, not the sleep.
    static let longestNight: TimeInterval = 12 * 3600
    /// The nap offered when nothing better is known.
    static let defaultNap: TimeInterval = 30 * 60

    // MARK: - Nights

    /// The windows that could be the night of `day`, best first.
    static func nightOptions(
        for day: Date,
        sessions: [SleepSession],
        goalHours: Double,
        now: Date,
        phoneDown: Date? = nil,
        lastActive: Date? = nil,
        calendar: Calendar = .current
    ) -> [SleepSuggestion] {
        let wakeDay = calendar.startOfDay(for: day)
        guard wakeDay <= calendar.startOfDay(for: now) else { return [] }
        // A session already running is this night. A second one would only
        // overlap it, so there is nothing to offer.
        guard phoneDown == nil else { return [] }

        let nights = sessions
            .filter { $0.kind == .night && $0.wake <= now }
            .sorted { $0.wake > $1.wake }
        let recent = Array(nights.prefix(sample))
        var offers: [SleepSuggestion] = []

        if recent.count >= 3 {
            let bedMinutes = median(recent.map { Stats.minuteOfNight($0.bedtime) })
            let wakeMinutes = median(recent.map { Stats.minuteOfNight($0.wake) })
            let bed = nightAxis(bedMinutes, on: wakeDay, calendar: calendar)
            var wake = nightAxis(wakeMinutes, on: wakeDay, calendar: calendar)
            if wake <= bed {
                wake = calendar.date(byAdding: .day, value: 1, to: wake) ?? wake
            }
            offers.append(
                SleepSuggestion(
                    kind: .night,
                    bedtime: snap(bed),
                    wake: snap(wake),
                    basis: .history(nights: recent.count),
                    label: "Your usual night",
                    reason: "The middle of your last \(recent.count) nights."
                )
            )
        }

        if let last = recent.first, let span = moved(last, to: wakeDay, calendar: calendar) {
            offers.append(
                SleepSuggestion(
                    kind: .night,
                    bedtime: span.bed,
                    wake: span.wake,
                    basis: .recent(day: last.day),
                    label: "Last night",
                    reason: "The same times as your last night, \(Fmt.span(last.bedtime, last.wake))."
                )
            )
        }

        if let active = lastActive, let offer = phoneOffer(active, goalHours: goalHours, now: now) {
            offers.append(offer)
        }

        if offers.isEmpty, let offer = goalOffer(on: wakeDay, goalHours: goalHours, now: now, calendar: calendar) {
            offers.append(offer)
        }

        let possible = accepted(offers, kind: .night, in: sessions, now: now)
        guard possible.isEmpty else { return possible }
        // Every guess drawn from history turned out to be impossible for this
        // day, so start from the goal rather than leaving the editor with none.
        guard let goal = goalOffer(on: wakeDay, goalHours: goalHours, now: now, calendar: calendar)
        else { return [] }
        return accepted([goal], kind: .night, in: sessions, now: now)
    }

    /// The best single guess for the night of `day`.
    static func night(
        for day: Date,
        sessions: [SleepSession],
        goalHours: Double,
        now: Date,
        phoneDown: Date? = nil,
        lastActive: Date? = nil,
        calendar: Calendar = .current
    ) -> SleepSuggestion? {
        nightOptions(
            for: day,
            sessions: sessions,
            goalHours: goalHours,
            now: now,
            phoneDown: phoneDown,
            lastActive: lastActive,
            calendar: calendar
        ).first
    }

    // MARK: - Naps

    /// The windows that could be a nap on `day`, best first: the middle of the
    /// naps this person takes, the last one, or the afternoon slot.
    static func napOptions(
        for day: Date,
        sessions: [SleepSession],
        now: Date,
        calendar: Calendar = .current
    ) -> [SleepSuggestion] {
        let wakeDay = calendar.startOfDay(for: day)
        guard wakeDay <= calendar.startOfDay(for: now) else { return [] }

        let naps = sessions
            .filter { $0.kind == .nap && $0.wake <= now }
            .sorted { $0.wake > $1.wake }
        let recent = Array(naps.prefix(sample))
        var offers: [SleepSuggestion] = []

        if recent.count >= 2 {
            let starts = median(recent.map { minuteOfDay($0.bedtime, calendar: calendar) })
            let lengths = min(
                max(median(recent.map(\.window)), SessionKind.napFloor),
                SessionKind.napCeiling - step
            )
            let bed = snap(dayTime(starts, on: wakeDay, calendar: calendar))
            offers.append(
                SleepSuggestion(
                    kind: .nap,
                    bedtime: bed,
                    wake: snap(bed.addingTimeInterval(lengths)),
                    basis: .history(nights: recent.count),
                    label: "Your usual nap",
                    reason: "The middle of your last \(recent.count) naps."
                )
            )
        }

        if let last = recent.first, let span = moved(last, to: wakeDay, calendar: calendar) {
            offers.append(
                SleepSuggestion(
                    kind: .nap,
                    bedtime: span.bed,
                    wake: span.wake,
                    basis: .recent(day: last.day),
                    label: "Last nap",
                    reason: "The same times as your last nap, \(Fmt.span(last.bedtime, last.wake))."
                )
            )
        }

        if offers.isEmpty {
            let anchor = min(now, dayTime(14 * 60, on: wakeDay, calendar: calendar))
            let wake = snapDown(anchor)
            let bed = wake.addingTimeInterval(-defaultNap)
            if wakeDay <= bed {
                offers.append(
                    SleepSuggestion(
                        kind: .nap,
                        bedtime: bed,
                        wake: wake,
                        basis: .standard,
                        label: "An afternoon nap",
                        reason: "Half an hour, to fill in a rest you remember."
                    )
                )
            }
        }

        return accepted(offers, kind: .nap, in: sessions, now: now)
    }

    /// The best single guess for a nap on `day`.
    static func nap(
        for day: Date,
        sessions: [SleepSession],
        now: Date,
        calendar: Calendar = .current
    ) -> SleepSuggestion? {
        napOptions(for: day, sessions: sessions, now: now, calendar: calendar).first
    }

    // MARK: - Offers

    /// Last time the phone was used and how long a night usually lasts. Aimed
    /// at the goal when that has already passed, at now when it has not.
    private static func phoneOffer(
        _ active: Date,
        goalHours: Double,
        now: Date
    ) -> SleepSuggestion? {
        let bedtime = snap(active)
        let target = bedtime.addingTimeInterval(goalSeconds(goalHours))
        let wake = snapDown(min(target, now))
        guard wake.timeIntervalSince(bedtime) >= shortestNight else { return nil }
        return SleepSuggestion(
            kind: .night,
            bedtime: bedtime,
            wake: wake,
            basis: .phone,
            label: "From your last pickup",
            reason: "You last used your phone at \(Fmt.clock(active))."
        )
    }

    /// Nothing learned yet: the goal, ending at a usual morning.
    private static func goalOffer(
        on wakeDay: Date,
        goalHours: Double,
        now: Date,
        calendar: Calendar
    ) -> SleepSuggestion? {
        guard
            let ideal = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: wakeDay),
            ideal <= now
        else { return nil }
        let wake = snap(ideal)
        return SleepSuggestion(
            kind: .night,
            bedtime: wake.addingTimeInterval(-goalSeconds(goalHours)),
            wake: wake,
            basis: .goal(hours: goalHours),
            label: "A full \(Fmt.goal(goalHours)) night",
            reason: "No nights yet, so this is your \(Fmt.goal(goalHours)) goal."
        )
    }

    /// Keeps only what could really be recorded on that day: not in the future,
    /// the right length for its kind, and clear of everything already stored.
    /// A nap that would sit on another session slides earlier before it is
    /// dropped, which is what a second nap of the day usually needs. It is then
    /// no longer the time it was named after, so it says what it is instead and
    /// comes last.
    private static func accepted(
        _ offers: [SleepSuggestion],
        kind: SessionKind,
        in sessions: [SleepSession],
        now: Date
    ) -> [SleepSuggestion] {
        var result: [SleepSuggestion] = []
        var slid: SleepSuggestion?
        var seen = Set<String>()

        for offer in offers {
            var candidate = offer
            let attempts = kind == .nap ? 4 : 1
            for _ in 0..<attempts {
                guard fits(candidate, kind: kind, in: sessions, now: now) else {
                    candidate.bedtime = candidate.bedtime.addingTimeInterval(-3600)
                    candidate.wake = candidate.wake.addingTimeInterval(-3600)
                    continue
                }
                let key = "\(Int(candidate.bedtime.timeIntervalSince1970 / 60))-\(Int(candidate.wake.timeIntervalSince1970 / 60))"
                if candidate.bedtime == offer.bedtime {
                    if seen.insert(key).inserted { result.append(candidate) }
                } else if slid == nil {
                    candidate.label = "Earlier that day"
                    candidate.reason = "As long as your naps tend to be, at a time that was free."
                    slid = candidate
                }
                break
            }
            if result.count == 3 { break }
        }
        if let slid, result.count < 3, !result.contains(where: { $0.id == slid.id }) {
            result.append(slid)
        }
        return result
    }

    private static func fits(
        _ offer: SleepSuggestion,
        kind: SessionKind,
        in sessions: [SleepSession],
        now: Date
    ) -> Bool {
        guard offer.wake <= now else { return false }
        let window = offer.window
        if kind == .night {
            guard window >= shortestNight, window <= longestNight else { return false }
        } else {
            guard window >= SessionKind.napFloor, window < SessionKind.napCeiling else { return false }
        }
        let record = SleepSession(
            bedtime: offer.bedtime,
            wake: offer.wake,
            source: .manual,
            kind: kind
        )
        return SessionRules.covering(record, in: sessions).isEmpty
    }

    // MARK: - Arithmetic

    private static func goalSeconds(_ hours: Double) -> TimeInterval {
        min(12, max(4, hours)) * 3600
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }

    /// Rounds a time onto the suggestion grid, so a guess reads like a time a
    /// person would have typed.
    private static func snap(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / step).rounded() * step)
    }

    private static func snapDown(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / step).rounded(.down) * step)
    }

    /// A clock time measured from 18:00 the evening before, the axis the rest of
    /// the app reads nights on, placed on the night that ends on `wakeDay`.
    private static func nightAxis(_ minutes: Double, on wakeDay: Date, calendar: Calendar) -> Date {
        let evening = calendar.date(byAdding: .day, value: -1, to: wakeDay) ?? wakeDay
        let clock = 18 * 60 + Int(minutes.rounded())
        let day = clock < 1440 ? evening : wakeDay
        return dayTime(Double(clock % 1440), on: day, calendar: calendar)
    }

    private static func minuteOfDay(_ date: Date, calendar: Calendar) -> Double {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return Double((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }

    private static func dayTime(_ minutes: Double, on day: Date, calendar: Calendar) -> Date {
        // Set as a clock time, not counted from midnight: twice a year those
        // are an hour apart.
        let clock = min(1439, max(0, Int(minutes.rounded())))
        return calendar.date(bySettingHour: clock / 60, minute: clock % 60, second: 0, of: day)
            ?? calendar.startOfDay(for: day).addingTimeInterval(minutes * 60)
    }

    /// The same clock times, moved onto the night that ends on `wakeDay`.
    private static func moved(
        _ session: SleepSession,
        to wakeDay: Date,
        calendar: Calendar
    ) -> (bed: Date, wake: Date)? {
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: session.wake),
            to: wakeDay
        ).day ?? 0
        guard
            let bed = calendar.date(byAdding: .day, value: days, to: session.bedtime),
            let wake = calendar.date(byAdding: .day, value: days, to: session.wake)
        else { return nil }
        return (snap(bed), snap(wake))
    }
}
