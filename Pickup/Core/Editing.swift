import Foundation

/// What is wrong with a night that is being typed in.
enum DraftIssue: Equatable, Sendable {
    case windowTooShort
    case windowTooLong
    case wakeInFuture
    case asleepBeyondWindow
    case dayTaken

    var message: String {
        switch self {
        case .windowTooShort:
            return "A night needs at least an hour in bed."
        case .windowTooLong:
            return "That is longer than a night. Check the bed and wake dates."
        case .wakeInFuture:
            return "The wake time is still in the future."
        case .asleepBeyondWindow:
            return "Time asleep cannot be longer than time in bed."
        case .dayTaken:
            return "Another night is already filed on that day."
        }
    }
}

/// A night being entered or corrected. Every rule that keeps a night sane lives
/// here, away from the views, so the editor cannot produce a night the rest of
/// the app would have to defend against.
struct NightDraft: Equatable, Sendable {
    /// A night shorter than this is a nap, not a night.
    static let shortest: TimeInterval = 3600
    /// Longer than this and one of the dates is wrong.
    static let longest: TimeInterval = 16 * 3600
    /// A window this close to the sleep it holds was never measured separately.
    static let filled: TimeInterval = 120
    /// The length `blank` starts from when the evening before is unusable.
    static let seeded: TimeInterval = 8 * 3600

    var id: UUID?
    var bedtime: Date
    var wake: Date
    var asleep: TimeInterval
    var note: String
    var stages: [Stage]
    var source: SleepSource

    init(
        id: UUID? = nil,
        bedtime: Date,
        wake: Date,
        asleep: TimeInterval? = nil,
        note: String = "",
        stages: [Stage] = [],
        source: SleepSource = .manual
    ) {
        self.id = id
        self.bedtime = bedtime
        self.wake = wake
        self.asleep = min(max(0, asleep ?? max(0, wake.timeIntervalSince(bedtime))), max(0, wake.timeIntervalSince(bedtime)))
        self.note = note
        self.stages = stages
        self.source = source
    }

    init(night: SleepNight) {
        self.init(
            id: night.id,
            bedtime: night.bedtime,
            wake: night.wake,
            asleep: night.asleep,
            note: night.note,
            stages: night.stages,
            source: night.source
        )
    }

    /// A night to start from: the evening before `day`, to 07:00 on it. A day
    /// still in progress gets a night that ends now, so nothing opens invalid.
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

    /// The calendar day the night is filed under: the day you woke up.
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

    /// Moves the whole night to another wake day, keeping its clock times.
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
    }

    // MARK: - Rules

    func validate(in nights: [SleepNight], now: Date = Date(), calendar: Calendar = .current) -> DraftIssue? {
        if wake > now { return .wakeInFuture }
        if window < Self.shortest { return .windowTooShort }
        if window > Self.longest { return .windowTooLong }
        if asleep > window + 1 { return .asleepBeyondWindow }
        let taken = nights.contains { other in
            other.id != id && calendar.isDate(other.day, inSameDayAs: day)
        }
        return taken ? .dayTaken : nil
    }

    func night(existing: SleepNight?) -> SleepNight {
        SleepNight(
            id: id ?? existing?.id ?? UUID(),
            bedtime: bedtime,
            wake: wake,
            asleep: asleep,
            source: source,
            stages: stages,
            note: note
        )
    }
}
