import Foundation

/// One sighting of the phone being in use: the app was on screen, or the
/// background probe found the phone unlocked. iOS does not let a background app
/// see other apps, so this is evidence of a waking, not a full record of one.
struct AwakeMark: Codable, Equatable, Sendable {
    /// How long one sighting counts as awake: the moment it happened, with a
    /// little either side for the time it takes to fall asleep again.
    static let span: TimeInterval = 10 * 60

    /// The middle of the waking.
    var at: Date

    var start: Date { at.addingTimeInterval(-Self.span / 2) }

    var end: Date { at.addingTimeInterval(Self.span / 2) }
}

/// Turns what the phone saw into awake time inside a sleep.
enum PhoneUse {
    /// Two sightings this close are one waking, so five minutes of checking the
    /// time does not read as two separate wakes.
    static let gap: TimeInterval = 10 * 60
    /// Anything shorter than this is a glance, not a waking worth subtracting.
    static let shortest: TimeInterval = 5 * 60

    /// Every awake stretch inside the window: the ones the phone saw in use and
    /// the ones motion already found, merged so an overlap is counted once.
    static func awake(
        _ marks: [AwakeMark],
        plus found: [Stage] = [],
        from start: Date,
        to end: Date
    ) -> [Stage] {
        var pieces = found.filter { $0.kind == .awake && $0.end > start && $0.start < end }
        pieces += marks
            .filter { $0.end > start && $0.start < end }
            .map { Stage(kind: .awake, start: $0.start, end: $0.end) }

        let inside = pieces
            .map { Stage(kind: .awake, start: max(start, $0.start), end: min(end, $0.end)) }
            .filter { $0.end > $0.start }
            .sorted { $0.start < $1.start }

        var merged: [Stage] = []
        for piece in inside {
            if var last = merged.last, piece.start.timeIntervalSince(last.end) <= gap {
                last.end = max(last.end, piece.end)
                merged[merged.count - 1] = last
            } else {
                merged.append(piece)
            }
        }
        return merged.filter { $0.duration >= shortest }
    }

    /// The session with its wakings applied. A session imported from Health is
    /// left alone: its own stages already say what was slept.
    static func applying(_ marks: [AwakeMark], to session: SleepSession) -> SleepSession {
        guard session.source != .health else { return session }
        let stages = awake(marks, plus: session.stages, from: session.bedtime, to: session.wake)
        guard !stages.isEmpty else { return session }
        var result = session
        result.stages = stages
        result.asleep = max(0, session.window - stages.reduce(0) { $0 + $1.duration })
        return result
    }
}

/// When a pick-up ends the night instead of interrupting it.
enum WakeWindow {
    /// A pick-up this close to the usual wake is the morning one. Further away
    /// is a waking inside the night.
    static let span: TimeInterval = 3 * 3600

    static func isMorning(
        _ date: Date,
        sessions: [SleepSession],
        calendar: Calendar = .current
    ) -> Bool {
        let hour = calendar.component(.hour, from: date)
        guard let typical = Stats.typicalWake(sessions) else {
            return hour >= 5 && hour <= 13
        }
        let parts = calendar.dateComponents([.hour, .minute], from: typical)
        guard let target = calendar.date(
            bySettingHour: parts.hour ?? 7,
            minute: parts.minute ?? 0,
            second: 0,
            of: date
        ) else {
            return hour >= 5 && hour <= 13
        }
        return abs(date.timeIntervalSince(target)) <= span
    }
}
