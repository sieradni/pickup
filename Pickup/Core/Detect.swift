import Foundation

/// Resolves two records of the same sleep into one. Callers only pair sessions
/// whose windows overlap, so a nap is never folded into a neighbouring night.
enum SleepMerge {
    /// Health knows the stages and the real window; pickup knows when you got up.
    /// A session marked by hand is never overruled by an inferred one.
    static func merge(_ a: SleepSession, _ b: SleepSession) -> SleepSession {
        if a.source == .health, b.source == .health {
            return keepingReview(a.asleep >= b.asleep ? a : b, a, b)
        }
        if a.source != .health, b.source != .health {
            if a.source == .manual, b.source != .manual { return keepingReview(a, a, b) }
            if b.source == .manual, a.source != .manual { return keepingReview(b, a, b) }
            let chosen = a.window >= b.window ? a : b
            return keepingReview(withAwake(chosen, a, b), a, b)
        }

        let health = a.source == .health ? a : b
        let pickup = a.source == .health ? b : a

        var bedtime = min(health.bedtime, pickup.bedtime)
        if health.bedtime.timeIntervalSince(bedtime) > 2 * 3600 {
            bedtime = health.bedtime
        }

        var wake = health.wake
        let delta = pickup.wake.timeIntervalSince(health.wake)
        if delta >= -1800, delta <= 3 * 3600 {
            wake = max(health.wake, pickup.wake)
        }

        let asleep = min(health.asleep, wake.timeIntervalSince(bedtime))
        return SleepSession(
            id: health.id,
            bedtime: bedtime,
            wake: wake,
            asleep: max(0, asleep),
            source: .health,
            kind: SessionKind(window: max(0, wake.timeIntervalSince(bedtime))),
            stages: health.stages,
            reviewed: health.reviewed || pickup.reviewed
        )
    }

    /// Folds an imported view of a sleep into the row already on disk, which
    /// keeps its identity: Health samples are keyed by the session id, so a
    /// merge that replaced it would orphan everything the app had written for
    /// that night and write a second copy instead.
    static func adopting(_ existing: SleepSession, _ incoming: SleepSession) -> SleepSession {
        var result = merge(existing, incoming)
        result.id = existing.id
        return result
    }

    /// Movement seen inside a night is the same night seen twice: keep the
    /// longer window, and the awake time either record found inside it. A
    /// session typed in is left as it was typed.
    private static func withAwake(
        _ chosen: SleepSession,
        _ a: SleepSession,
        _ b: SleepSession
    ) -> SleepSession {
        guard chosen.source == .pickup else { return chosen }
        let found = (a.stages + b.stages).filter { $0.kind == .awake }
        let stages = PhoneUse.awake([], plus: found, from: chosen.bedtime, to: chosen.wake)
        guard !stages.isEmpty else { return chosen }
        var result = chosen
        result.stages = stages
        result.asleep = max(0, chosen.window - stages.reduce(0) { $0 + $1.duration })
        return result
    }

    /// Once either record has been looked at, the one merged out of them has
    /// been too: a detection that grows a night already accepted must not put
    /// it back in front of someone to accept a second time.
    private static func keepingReview(
        _ chosen: SleepSession,
        _ a: SleepSession,
        _ b: SleepSession
    ) -> SleepSession {
        var result = chosen
        result.reviewed = a.reviewed || b.reviewed
        return result
    }
}

/// When the background probe should next look for a wake.
enum Probe {
    /// Aim slightly before the usual wake, so the probe lands on the pickup.
    static let lead: TimeInterval = 20 * 60
    /// No history yet: the fixed guess.
    static let fallback: TimeInterval = 4 * 3600
    /// The probe ran but the night was not over: try again soon.
    static let retry: TimeInterval = 45 * 60
    /// The night was closed: aim at the following one.
    static let settle: TimeInterval = 6 * 3600
    /// Never schedule further out than a day.
    static let horizon: TimeInterval = 24 * 3600
    /// A target this close is the present, not the next wake.
    static let imminent: TimeInterval = 60

    /// The wake time this pattern keeps returning to, minus the lead. A target
    /// already in the past rolls to the next occurrence rather than firing now.
    static func next(from date: Date, sessions: [SleepSession], calendar: Calendar = .current) -> Date {
        guard let typical = Stats.typicalWake(sessions) else {
            return date.addingTimeInterval(fallback)
        }
        let parts = calendar.dateComponents([.hour, .minute], from: typical)
        var target: Date?
        for offset in 0...1 {
            guard
                let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: date)),
                let wake = calendar.date(
                    bySettingHour: parts.hour ?? 7,
                    minute: parts.minute ?? 0,
                    second: 0,
                    of: day
                )
            else { continue }
            let at = wake.addingTimeInterval(-lead)
            if at.timeIntervalSince(date) > imminent {
                target = at
                break
            }
        }
        let base = target ?? date.addingTimeInterval(fallback)
        return min(base, date.addingTimeInterval(horizon))
    }

    /// A probe that arrived too early is retried soon instead of waiting a day.
    static func after(_ date: Date, recorded: Bool) -> Date {
        date.addingTimeInterval(recorded ? settle : retry)
    }
}
