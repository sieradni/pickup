import Foundation

/// What a recorded sleep is. Stored with the session rather than derived on
/// every read, so a nap keeps reading as a nap even after it is corrected.
enum SessionKind: String, Codable, Hashable, Identifiable, Sendable {
    case night
    case nap

    /// Anything shorter than this is a nap.
    static let napCeiling: TimeInterval = 3 * 3600
    /// The shortest sleep worth recording on its own.
    static let napFloor: TimeInterval = 20 * 60

    init(window: TimeInterval) {
        self = window < Self.napCeiling ? .nap : .night
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .night: return "Night"
        case .nap: return "Nap"
        }
    }

    var symbol: String {
        switch self {
        case .night: return "moon.stars.fill"
        case .nap: return "sun.horizon.fill"
        }
    }
}

/// The rules that let several sleeps share a day. Two records of the same sleep
/// are one session, and no two sessions may cover the same time.
enum SessionRules {
    /// Windows overlap this much only when they are the same sleep recorded
    /// twice, which happens routinely: motion, a probe and Health can all see
    /// the same rest.
    static let sameSleep: TimeInterval = 2 * 60

    /// A still phone is weaker evidence by day than at night: a desk, a
    /// cinema and a nap look the same. Rests shorter than this are left out of
    /// motion detection; the Offer naps setting turns the question off.
    static let motionNapFloor: TimeInterval = 45 * 60

    static func overlap(_ a: SleepSession, _ b: SleepSession) -> TimeInterval {
        max(0, min(a.wake, b.wake).timeIntervalSince(max(a.bedtime, b.bedtime)))
    }

    static func overlaps(_ a: SleepSession, _ b: SleepSession) -> Bool {
        overlap(a, b) > sameSleep
    }

    /// Every session whose window already covers part of this one.
    static func covering(_ candidate: SleepSession, in sessions: [SleepSession]) -> [SleepSession] {
        sessions.filter { $0.id != candidate.id && overlaps($0, candidate) }
    }

    /// The session a new record is another view of, if there is one.
    static func matching(_ session: SleepSession, in sessions: [SleepSession]) -> SleepSession? {
        sessions
            .filter { $0.id != session.id }
            .max { overlap($0, session) < overlap($1, session) }
            .flatMap { overlap($0, session) > sameSleep ? $0 : nil }
    }

    /// The earliest clock hour a bedtime reads as a night. An early night at
    /// 19:00 is a night, not an evening rest.
    static let nightStartHour = 19
    /// The latest a daytime rest can end and still be a nap. A rest that runs
    /// past it is the evening, not a nap.
    static let napEndHour = 21

    /// A night is the phone down in the evening and up in the morning, long
    /// enough that the day was spent asleep. `earliestWakeHour` is 04:00 for a
    /// gap between two app opens, where a phone used at 03:00 is a waking
    /// inside the night; motion passes an earlier hour, since a rest that the
    /// phone saw end in movement is a real wake, not a check of the time.
    static func night(
        _ start: Date,
        _ end: Date,
        earliestWakeHour: Int = 4,
        calendar: Calendar = .current
    ) -> SleepSession? {
        let window = end.timeIntervalSince(start)
        guard window >= SessionKind.napCeiling, window <= 16 * 3600 else { return nil }
        let started = calendar.component(.hour, from: start)
        let ended = calendar.component(.hour, from: end)
        guard started >= nightStartHour || started <= 5 else { return nil }
        guard ended >= earliestWakeHour, ended <= 15 else { return nil }
        return SleepSession(bedtime: start, wake: end, source: .pickup, kind: .night, basis: .use)
    }

    /// A nap starts and ends on the same day, away from the night.
    static func nap(
        _ start: Date,
        _ end: Date,
        calendar: Calendar = .current
    ) -> SleepSession? {
        let window = end.timeIntervalSince(start)
        guard window >= SessionKind.napFloor, window < SessionKind.napCeiling else { return nil }
        let started = calendar.component(.hour, from: start)
        // A nap usually starts and ends on one day. A doze that starts late in
        // the evening and ends after midnight is a nap on the day it ended: it
        // is far too short to be the night. Anything longer is left to the
        // night rules, which read the window rather than the calendar day.
        let sameDay = calendar.isDate(start, inSameDayAs: end)
        guard sameDay || started >= napEndHour else { return nil }
        // The cut-off is minute-precise: a rest that ends at 21:00 is a nap,
        // one that ends at 21:01 is not.
        guard started >= 6, atOrBefore(napEndHour, end, calendar: calendar) else { return nil }
        return SleepSession(bedtime: start, wake: end, source: .pickup, kind: .nap)
    }

    /// Whether a time is at or before an hour of its own day.
    private static func atOrBefore(
        _ hour: Int,
        _ date: Date,
        calendar: Calendar = .current
    ) -> Bool {
        guard let cutoff = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date) else {
            return false
        }
        return date <= cutoff
    }

    /// What a gap between two app opens means. Only a long evening gap is a
    /// night; a shorter daytime gap is a switched-off screen, not a rest, so
    /// naps are never inferred here. Motion history and the Nap button are what
    /// record a nap.
    static func gap(
        from start: Date,
        to end: Date,
        calendar: Calendar = .current
    ) -> SleepSession? {
        night(start, end, calendar: calendar)
    }

    /// What a rest window means: a night when it looks like one, a nap when it
    /// is short and daytime, and nothing for the rest of the day's stillness.
    /// Movement the rest survived is kept inside it as awake time.
    static func session(
        from rest: MotionRest,
        calendar: Calendar = .current
    ) -> SleepSession? {
        let found: SleepSession?
        // An early riser who got up at 03:30 is a night, because the phone saw
        // the movement that ended it. An app open at that hour is not: the
        // small-hours path keeps the night running instead of cutting it there.
        if let overnight = night(rest.start, rest.end, earliestWakeHour: 3, calendar: calendar) {
            found = overnight
        } else if let candidate = nap(rest.start, rest.end, calendar: calendar),
                  candidate.window >= motionNapFloor {
            found = candidate
        } else {
            found = nil
        }
        guard var session = found else { return nil }
        session.basis = .motion
        return withAwake(session, rest.awake)
    }

    /// A sleep long enough to be the day's main one, begun by day: after a
    /// night shift, or a whole night missed. A phone left on a desk looks the
    /// same, so this is only ever a question, until the person has a habit of
    /// sleeping at that time.
    static func daySleep(
        from rest: MotionRest,
        calendar: Calendar = .current
    ) -> SleepSession? {
        guard rest.duration >= daySleepFloor, rest.duration <= SessionRecovery.longest else { return nil }
        let started = calendar.component(.hour, from: rest.start)
        guard started >= 6, started < nightStartHour else { return nil }
        let session = SleepSession(
            bedtime: rest.start,
            wake: rest.end,
            source: .pickup,
            kind: .night,
            basis: .motion
        )
        return withAwake(session, rest.awake)
    }

    /// The shortest daytime stillness worth asking about as a main sleep.
    static let daySleepFloor: TimeInterval = 5 * 3600
    /// A night this long was the day's main sleep, so the day has had one.
    static let mainSleep: TimeInterval = 4 * 3600
    /// Recorded nights near this time of day that make it a habit.
    static let habit = 3
    /// How near they have to have started.
    static let habitSpan: TimeInterval = 2.5 * 3600

    /// Whether this person already sleeps at this time of day, going by the
    /// last two weeks of nights. It is what turns a question into a record for
    /// someone who works nights.
    static func isHabitual(_ session: SleepSession, in sessions: [SleepSession]) -> Bool {
        let nights = sessions
            .filter { $0.kind == .night && $0.wake <= session.bedtime }
            .prefix(14)
        let near = nights.filter { night in
            let apart = abs(Stats.minuteOfNight(night.bedtime) - Stats.minuteOfNight(session.bedtime))
            return min(apart, 1440 - apart) * 60 <= habitSpan
        }
        return near.count >= habit
    }

    /// Puts the movement that did not end the rest inside it as awake time, so
    /// the night keeps its length and the editor can show where the waking was.
    private static func withAwake(_ session: SleepSession, _ awake: [AwakeSpan]) -> SleepSession {
        let stages = awake
            .filter { $0.start >= session.bedtime && $0.end <= session.wake && $0.duration >= 60 }
            .map { Stage(kind: .awake, start: $0.start, end: $0.end) }
        guard !stages.isEmpty else { return session }
        var result = session
        result.stages = stages
        result.asleep = max(0, session.window - stages.reduce(0) { $0 + $1.duration })
        return result
    }

    /// A gap between two app opens that is not a night yet but holds one: the
    /// phone was put down in the evening and turned on again in the small hours.
    /// Its onset must be kept, or the night that follows is cut in two and
    /// starts at the time of the waking.
    static func nightInProgress(
        from start: Date,
        to end: Date,
        calendar: Calendar = .current
    ) -> Bool {
        let window = end.timeIntervalSince(start)
        guard window >= 1.5 * 3600 else { return false }
        let started = calendar.component(.hour, from: start)
        let ended = calendar.component(.hour, from: end)
        // Deep night only: an app open at half past midnight is still evening
        // use, and moving the bedtime there is what the app means by last use.
        // The window is an interval, so a gap that crosses midnight reads the
        // same as one inside the evening.
        guard ended >= 2, ended <= 5 else { return false }
        return started >= 19 || started <= 5
    }
}

/// One wake day's sleep: the night and any naps filed under it.
struct SleepDay: Identifiable, Hashable, Sendable {
    var day: Date
    /// Oldest first, so the day reads the way it happened.
    var sessions: [SleepSession]

    var id: Date { day }

    /// The longest night on the day; a day with only naps falls back to its
    /// longest session.
    var mainNight: SleepSession? {
        let nights = sessions.filter { $0.kind == .night }
        if let longest = nights.max(by: { $0.asleep < $1.asleep }) {
            return longest
        }
        return sessions.max(by: { $0.asleep < $1.asleep })
    }

    var naps: [SleepSession] { sessions.filter { $0.kind == .nap } }

    var hasNight: Bool { sessions.contains { $0.kind == .night } }

    var asleep: TimeInterval { sessions.reduce(0) { $0 + $1.asleep } }

    var window: TimeInterval { sessions.reduce(0) { $0 + $1.window } }

    var hours: Double { asleep / 3600 }

    var efficiency: Double { window > 0 ? min(1, asleep / window) : 0 }

    init(day: Date, sessions: [SleepSession]) {
        self.day = day
        self.sessions = sessions.sorted { $0.bedtime < $1.bedtime }
    }
}

enum SleepDays {
    /// Groups sessions into wake days, newest first.
    static func group(
        _ sessions: [SleepSession],
        calendar: Calendar = .current
    ) -> [SleepDay] {
        var buckets: [Date: [SleepSession]] = [:]
        for session in sessions {
            let day = calendar.startOfDay(for: session.day)
            buckets[day, default: []].append(session)
        }
        return buckets
            .map { SleepDay(day: $0.key, sessions: $0.value) }
            .sorted { $0.day > $1.day }
    }

    static func on(
        _ day: Date,
        in sessions: [SleepSession],
        calendar: Calendar = .current
    ) -> SleepDay? {
        let target = calendar.startOfDay(for: day)
        let found = sessions.filter { calendar.isDate($0.day, inSameDayAs: target) }
        guard !found.isEmpty else { return nil }
        return SleepDay(day: target, sessions: found)
    }
}

/// What a session that was started and never ended becomes.
enum Recovery: Equatable, Sendable {
    /// Still a plausible sleep that has not ended yet.
    case none
    /// A sleep that ended at this time.
    case closed(Date)
    /// A press left running for longer than any sleep: nothing should be stored.
    case discarded
}

/// Ends a live session nobody stopped. A forgotten press must not follow the
/// user around for days, and it must not become a record for a sleep that never
/// happened either.
enum SessionRecovery {
    /// Longer than any night the app records; the editor's own ceiling.
    static let longest: TimeInterval = 16 * 3600

    /// What to do with a session still open when the app next sees it. Past the
    /// longest plausible sleep it is closed at the wake time the pattern keeps
    /// returning to, so the record reads like a night and the review banner
    /// offers to correct it. When even that cannot make a plausible night, the
    /// press was a mistake and nothing is stored for it.
    static func resolve(
        bedtime: Date,
        now: Date,
        sessions: [SleepSession],
        goalHours: Double,
        calendar: Calendar = .current
    ) -> Recovery {
        guard now.timeIntervalSince(bedtime) > longest else { return .none }
        return estimate(
            bedtime: bedtime,
            now: now,
            sessions: sessions,
            goalHours: goalHours,
            calendar: calendar
        )
    }

    /// Where a sleep that began here most likely ended, when nothing saw it end.
    static func estimate(
        bedtime: Date,
        now: Date,
        sessions: [SleepSession],
        goalHours: Double,
        calendar: Calendar = .current
    ) -> Recovery {
        guard let wake = usualWake(
            after: bedtime,
            sessions: sessions,
            goalHours: goalHours,
            now: now,
            calendar: calendar
        ) else { return .discarded }
        let window = wake.timeIntervalSince(bedtime)
        guard window >= SessionKind.napCeiling, window <= longest else { return .discarded }
        return .closed(wake)
    }

    /// Whether this moment is too late to be the wake itself. Someone who opens
    /// the app at 14:00 did not sleep until 14:00: past the goal by this much,
    /// and past the usual wake too, the opening says nothing about when they
    /// got up.
    static func isLate(
        _ date: Date,
        after bedtime: Date,
        sessions: [SleepSession],
        goalHours: Double,
        calendar: Calendar = .current
    ) -> Bool {
        guard date.timeIntervalSince(bedtime) > goalHours * 3600 + late else { return false }
        guard let usual = nextUsualWake(after: bedtime, sessions: sessions, calendar: calendar) else {
            return true
        }
        return date.timeIntervalSince(usual) > late
    }

    static let late: TimeInterval = 3 * 3600

    /// The first time the usual wake comes round after enough sleep to be one.
    private static func nextUsualWake(
        after bedtime: Date,
        sessions: [SleepSession],
        calendar: Calendar
    ) -> Date? {
        guard let typical = Stats.typicalWake(sessions) else { return nil }
        let parts = calendar.dateComponents([.hour, .minute], from: typical)
        return calendar.nextDate(
            after: bedtime.addingTimeInterval(SessionKind.napCeiling),
            matching: DateComponents(hour: parts.hour ?? 7, minute: parts.minute ?? 0),
            matchingPolicy: .nextTime
        )
    }

    /// The usual wake after the bedtime, or the goal's length when there is
    /// nothing to learn from, as long as it has already happened.
    private static func usualWake(
        after bedtime: Date,
        sessions: [SleepSession],
        goalHours: Double,
        now: Date,
        calendar: Calendar
    ) -> Date? {
        if let wake = nextUsualWake(after: bedtime, sessions: sessions, calendar: calendar), wake <= now {
            return wake
        }
        let goal = bedtime.addingTimeInterval(min(12, max(4, goalHours)) * 3600)
        return goal <= now ? goal : nil
    }
}

/// What motion history says about a sleep somebody started with the button.
enum WakeEvidence {
    /// A phone is often still in use for a while after the button is pressed.
    static let settle: TimeInterval = 3 * 3600

    /// The rest this bedtime led to, once it is over. By day that is the first
    /// one, since a desk later in the afternoon is not the nap; at night it is
    /// the longest, since the first may be the phone waiting on the nightstand.
    static func rest(
        after bedtime: Date,
        in rests: [MotionRest],
        calendar: Calendar = .current
    ) -> MotionRest? {
        let candidates = rests
            .filter { rest in
                rest.start <= bedtime.addingTimeInterval(settle)
                    && rest.end.timeIntervalSince(max(bedtime, rest.start)) >= SessionKind.napFloor
            }
            .sorted { $0.start < $1.start }
        let hour = calendar.component(.hour, from: bedtime)
        let byDay = hour >= 6 && hour < SessionRules.nightStartHour
        let chosen = byDay
            ? candidates.first
            : candidates.max { $0.end.timeIntervalSince(max(bedtime, $0.start)) < $1.end.timeIntervalSince(max(bedtime, $1.start)) }
        guard let chosen, chosen.closed else { return nil }
        return chosen
    }
}
