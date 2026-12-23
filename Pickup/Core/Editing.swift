import Foundation

/// What is wrong with a session that is being typed in.
enum DraftIssue: Equatable, Sendable {
    case windowTooShort
    case windowTooLong
    case napTooLong
    case nightTooShort
    case wakeInFuture
    case asleepBeyondWindow
    case overlapsExisting

    var message: String {
        switch self {
        case .windowTooShort:
            return "A session needs at least 20 minutes in bed."
        case .windowTooLong:
            return "That is longer than a night. Check the bed and wake dates."
        case .napTooLong:
            return "A nap ends before 3 hours. Switch to Night for a longer sleep."
        case .nightTooShort:
            return "A night starts at 3 hours. Switch to Nap for a shorter sleep."
        case .wakeInFuture:
            return "The wake time is still in the future."
        case .asleepBeyondWindow:
            return "Time asleep cannot be longer than time in bed."
        case .overlapsExisting:
            return "That time is already part of another session."
        }
    }
}

/// One session being entered or corrected. Every rule that keeps a session sane
/// lives here, away from the views, so the editor cannot produce a session the
/// rest of the app would have to defend against.
struct NightDraft: Equatable, Sendable {
    /// The shortest session worth recording; anything below it is a doze.
    static let shortest: TimeInterval = SessionKind.napFloor
    /// Longer than this and one of the dates is wrong. The same ceiling a
    /// session that was never stopped is recovered against.
    static let longest: TimeInterval = SessionRecovery.longest
    /// A window this close to the sleep it holds was never measured separately.
    static let filled: TimeInterval = 120
    /// The length `blank` starts from when the evening before is unusable.
    static let seeded: TimeInterval = 8 * 3600
    /// The nap the editor opens with when there is no better guess.
    static let napLength: TimeInterval = 30 * 60

    var id: UUID?
    var bedtime: Date
    var wake: Date
    var asleep: TimeInterval
    var note: String
    var stages: [Stage]
    var source: SleepSource
    var kind: SessionKind
    /// Set once the kind was chosen rather than inferred from the window, so
    /// dragging the wake time later never turns a nap into a night behind the
    /// back of whoever is editing it.
    var kindPinned: Bool
    /// Whether the session behind this draft has been looked at.
    var reviewed: Bool

    init(
        id: UUID? = nil,
        bedtime: Date,
        wake: Date,
        asleep: TimeInterval? = nil,
        note: String = "",
        stages: [Stage] = [],
        source: SleepSource = .manual,
        kind: SessionKind? = nil,
        kindPinned: Bool? = nil,
        reviewed: Bool = false
    ) {
        let window = max(0, wake.timeIntervalSince(bedtime))
        self.id = id
        self.bedtime = bedtime
        self.wake = wake
        self.asleep = min(max(0, asleep ?? window), window)
        self.note = note
        self.stages = stages
        self.source = source
        self.kind = kind ?? SessionKind(window: window)
        self.kindPinned = kindPinned ?? (kind != nil)
        self.reviewed = reviewed
    }

    init(night session: SleepSession) {
        self.init(
            id: session.id,
            bedtime: session.bedtime,
            wake: session.wake,
            asleep: session.asleep,
            note: session.note,
            stages: session.stages,
            source: session.source,
            kind: session.kind,
            kindPinned: true,
            reviewed: session.reviewed
        )
    }

    /// The app's own guess, ready to be corrected. It is a full window, so the
    /// editor never opens on an invalid or partly-slept session.
    init(suggestion: SleepSuggestion) {
        self.init(
            bedtime: suggestion.bedtime,
            wake: suggestion.wake,
            asleep: suggestion.window,
            source: .manual,
            kind: suggestion.kind,
            kindPinned: true
        )
    }

    /// Takes a suggestion as the window, keeping any sleep already measured
    /// inside it when that still fits.
    mutating func apply(_ suggestion: SleepSuggestion) {
        let follows = abs(asleep - window) < Self.filled
        bedtime = suggestion.bedtime
        wake = suggestion.wake
        kind = suggestion.kind
        kindPinned = true
        settle(asleepFollowsWindow: follows)
    }

    /// True when the draft already holds exactly what was suggested, so a chip
    /// can show which one is in use.
    func matches(_ suggestion: SleepSuggestion) -> Bool {
        abs(bedtime.timeIntervalSince(suggestion.bedtime)) < 60
            && abs(wake.timeIntervalSince(suggestion.wake)) < 60
    }

    /// A session to start from: the evening before `day`, to 07:00 on it. A day
    /// still in progress gets a session that ends now, so nothing opens invalid.
    static func blank(for day: Date, now: Date = Date(), calendar: Calendar = .current) -> NightDraft {
        let wakeDay = calendar.startOfDay(for: day)
        var wake = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: wakeDay) ?? wakeDay
        if wake > now {
            wake = calendar.date(
                bySettingHour: calendar.component(.hour, from: now),
                minute: calendar.component(.minute, from: now),
                second: 0,
                of: wakeDay
            ) ?? now
        }
        let bedDay = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: wake)) ?? wakeDay
        let bed = calendar.date(bySettingHour: 23, minute: 0, second: 0, of: bedDay) ?? bedDay
        var draft = NightDraft(bedtime: bed, wake: wake, source: .manual)
        // Late in the evening "the evening before" is nearly a day back.
        if draft.window > longest {
            draft.bedtime = draft.wake.addingTimeInterval(-seeded)
            draft.asleep = draft.window
        }
        return draft
    }

    /// A nap for `day`: the afternoon slot, or the last half hour that already
    /// happened when the day is today.
    static func nap(for day: Date, now: Date = Date(), calendar: Calendar = .current) -> NightDraft {
        let wakeDay = calendar.startOfDay(for: day)
        var wake = calendar.date(bySettingHour: 14, minute: 0, second: 0, of: wakeDay) ?? wakeDay
        if wake > now {
            wake = calendar.date(
                bySettingHour: calendar.component(.hour, from: now),
                minute: calendar.component(.minute, from: now),
                second: 0,
                of: wakeDay
            ) ?? now
        }
        if wake < wakeDay {
            wake = wakeDay.addingTimeInterval(napLength)
        }
        let bed = max(wakeDay, wake.addingTimeInterval(-napLength))
        return NightDraft(bedtime: bed, wake: wake, source: .manual, kind: .nap)
    }

    /// The calendar day the session is filed under: the day you woke up.
    var day: Date { Calendar.current.startOfDay(for: wake) }

    var window: TimeInterval { max(0, wake.timeIntervalSince(bedtime)) }

    var awake: TimeInterval { max(0, window - asleep) }

    var efficiency: Double { window > 0 ? min(1, max(0, asleep / window)) : 0 }

    var hours: Double { asleep / 3600 }

    var isNew: Bool { id == nil }

    // MARK: - Editing

    mutating func setBed(_ date: Date) {
        let follows = abs(asleep - window) < Self.filled
        bedtime = date
        settle(asleepFollowsWindow: follows)
    }

    mutating func setWake(_ date: Date) {
        let follows = abs(asleep - window) < Self.filled
        wake = date
        settle(asleepFollowsWindow: follows)
    }

    /// Sets the bedtime from a clock, which says nothing about the date: it is
    /// the last time the clock showed that before the wake. Dragging 23:00 to
    /// 00:30 is going to bed later the same night, not a day and a half in bed.
    mutating func setBedClock(_ time: Date, calendar: Calendar = .current) {
        setBed(Self.last(time, before: wake, calendar: calendar))
        fitKind()
    }

    /// Sets the wake from a clock. The wake day stays, and the bedtime keeps its
    /// clock time on whichever side of midnight now comes before the wake.
    mutating func setWakeClock(_ time: Date, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        guard let moved = calendar.date(
            bySettingHour: parts.hour ?? 0,
            minute: parts.minute ?? 0,
            second: 0,
            of: wake
        ) else { return }
        let follows = abs(asleep - window) < Self.filled
        wake = moved
        bedtime = Self.last(bedtime, before: moved, calendar: calendar)
        settle(asleepFollowsWindow: follows)
        fitKind()
    }

    private static func last(_ time: Date, before end: Date, calendar: Calendar) -> Date {
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        return calendar.nextDate(
            after: end,
            matching: DateComponents(hour: parts.hour ?? 0, minute: parts.minute ?? 0),
            matchingPolicy: .nextTime,
            direction: .backward
        ) ?? time
    }

    /// The window is what makes a sleep a night or a nap, so the kind follows it
    /// instead of leaving a switch to be found and flipped by hand.
    mutating func fitKind() {
        kind = SessionKind(window: window)
    }

    mutating func moveBed(by delta: TimeInterval) {
        let follows = abs(asleep - window) < Self.filled
        bedtime = bedtime.addingTimeInterval(delta)
        settle(asleepFollowsWindow: follows)
    }

    mutating func moveWake(by delta: TimeInterval) {
        let follows = abs(asleep - window) < Self.filled
        wake = wake.addingTimeInterval(delta)
        settle(asleepFollowsWindow: follows)
    }

    mutating func setSlept(_ value: TimeInterval) {
        asleep = min(max(0, value), window)
    }

    mutating func setWindow(hours: Double) {
        let follows = abs(asleep - window) < Self.filled
        wake = bedtime.addingTimeInterval(max(0, hours) * 3600)
        settle(asleepFollowsWindow: follows)
    }

    /// Moves the whole session to another wake day, keeping its clock times.
    mutating func shiftDay(to day: Date, calendar: Calendar = .current) {
        let target = calendar.startOfDay(for: day)
        let offset = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: bedtime),
            to: calendar.startOfDay(for: wake)
        ).day ?? -1
        let bedParts = calendar.dateComponents([.hour, .minute], from: bedtime)
        let wakeParts = calendar.dateComponents([.hour, .minute], from: wake)
        // `offset` is how many days the bedtime sits before the wake day, so
        // the new bedtime is that many days before the new wake day.
        guard
            let bedDay = calendar.date(byAdding: .day, value: -offset, to: target),
            let newBed = calendar.date(
                bySettingHour: bedParts.hour ?? 23,
                minute: bedParts.minute ?? 0,
                second: 0,
                of: bedDay
            ),
            let newWake = calendar.date(
                bySettingHour: wakeParts.hour ?? 7,
                minute: wakeParts.minute ?? 0,
                second: 0,
                of: target
            )
        else { return }
        bedtime = newBed
        wake = newWake
        settle(asleepFollowsWindow: false)
    }

    mutating func shiftDay(by days: Int, calendar: Calendar = .current) {
        guard let target = calendar.date(byAdding: .day, value: days, to: wake) else { return }
        shiftDay(to: target, calendar: calendar)
    }

    private mutating func settle(asleepFollowsWindow follows: Bool) {
        asleep = follows ? window : min(asleep, window)
        if !kindPinned { kind = SessionKind(window: window) }
    }

    // MARK: - Rules

    func validate(in sessions: [SleepSession], now: Date = Date(), calendar: Calendar = .current) -> DraftIssue? {
        if wake > now { return .wakeInFuture }
        if window < Self.shortest { return .windowTooShort }
        if window > Self.longest { return .windowTooLong }
        // The window decides what a session is everywhere else in the app, so a
        // kind that no longer matches it is a mistake, not a preference.
        if kind == .nap, window >= SessionKind.napCeiling { return .napTooLong }
        if kind == .night, window < SessionKind.napCeiling { return .nightTooShort }
        if asleep > window + 1 { return .asleepBeyondWindow }
        let candidate = SleepSession(
            id: id ?? UUID(),
            bedtime: bedtime,
            wake: wake,
            asleep: asleep,
            source: source,
            kind: kind
        )
        let covered = sessions.contains { other in
            other.id != id && SessionRules.overlaps(other, candidate)
        }
        return covered ? .overlapsExisting : nil
    }

    func night(existing: SleepSession?) -> SleepSession {
        SleepSession(
            id: id ?? existing?.id ?? UUID(),
            bedtime: bedtime,
            wake: wake,
            asleep: asleep,
            source: source,
            kind: kind,
            stages: stages,
            note: note,
            reviewed: reviewed || existing?.reviewed == true || source == .manual
        )
    }
}
