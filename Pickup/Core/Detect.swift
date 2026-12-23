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
            return keepingReview(withAwake(better(a, b), a, b), a, b)
        }

        // Times someone typed or corrected are theirs. A press of the button
        // is not: Health may still know better when that sleep really ended.
        if let typed = [a, b].first(where: { $0.source == .manual && $0.reviewed }) { return typed }

        let health = a.source == .health ? a : b
        let pickup = a.source == .health ? b : a

        var bedtime = min(health.bedtime, pickup.bedtime)
        if health.bedtime.timeIntervalSince(bedtime) > 2 * 3600 {
            bedtime = health.bedtime
        }

        var wake = health.wake
        let delta = pickup.wake.timeIntervalSince(health.wake)
        // Motion sees the pickup itself. A time the app was opened, or a usual
        // wake, says nothing Health does not know better.
        let trusted = pickup.source == .manual || SleepBasis.rank(pickup.basis) >= 2
        let reach: TimeInterval = trusted ? 3 * 3600 : 45 * 60
        if delta >= -1800, delta <= reach {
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
        // Whatever the times became, what was written about them stays.
        result.note = existing.note.isEmpty ? incoming.note : existing.note
        return result
    }

    /// The better of two detections of one sleep. Times that were accepted are
    /// only ever extended. Otherwise the better measurement wins whatever its
    /// length: a gap that ran on until the app was opened at 14:00 must not
    /// beat the motion that saw the phone picked up at 07:00. Two readings of
    /// the motion history go to the second, which had more of it to read.
    private static func better(_ a: SleepSession, _ b: SleepSession) -> SleepSession {
        // The button knows when it was pressed; motion knows the rest.
        if a.basis == .marked, b.basis == .motion { return keepingBedtime(of: a, wakingWith: b) }
        if b.basis == .marked, a.basis == .motion { return keepingBedtime(of: b, wakingWith: a) }
        if !a.reviewed, !b.reviewed {
            let first = SleepBasis.rank(a.basis)
            let second = SleepBasis.rank(b.basis)
            if first != second { return first > second ? a : b }
            if a.basis == .motion { return b }
        }
        return a.window >= b.window ? a : b
    }

    private static func keepingBedtime(
        of marked: SleepSession,
        wakingWith seen: SleepSession
    ) -> SleepSession {
        guard !marked.reviewed || seen.wake > marked.wake else { return marked }
        var result = marked
        result.wake = seen.wake
        result.kind = SessionKind(window: result.window)
        result.asleep = result.window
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

    /// When to look again after a probe ran. A recorded night, or a day too far
    /// gone to still be the morning, waits for the next one; otherwise the
    /// night is probably not over, so it is tried again soon.
    static func following(
        _ date: Date,
        recorded: Bool,
        sessions: [SleepSession],
        calendar: Calendar = .current
    ) -> Date {
        let hour = calendar.component(.hour, from: date)
        let over: Bool
        if let typical = Stats.typicalWake(sessions) {
            var since = Stats.minuteOfNight(date) - Stats.minuteOfNight(typical)
            if since < 0 { since += 1440 }
            over = since > 6 * 60 && since < 18 * 60
        } else {
            over = hour > lastHour
        }
        guard recorded || over else { return after(date, recorded: false) }
        return next(from: date.addingTimeInterval(settle), sessions: sessions, calendar: calendar)
    }

    /// The last hour a probe is still about the night that just ended, when
    /// there is no usual wake to measure from.
    static let lastHour = 15

    /// A probe that arrived too early is retried soon instead of waiting a day.
    static func after(_ date: Date, recorded: Bool) -> Date {
        date.addingTimeInterval(recorded ? settle : retry)
    }
}
