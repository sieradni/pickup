import Foundation

enum MotionKind: Equatable, Sendable {
    case still
    case active
    case unknown
}

/// One motion sample reduced to what rest detection needs.
struct MotionSample: Equatable, Sendable {
    var start: Date
    var kind: MotionKind
}

/// A stretch inside a rest where the phone moved but the rest went on: a trip
/// out of bed, not the end of the night.
struct AwakeSpan: Equatable, Sendable {
    var start: Date
    var end: Date

    var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
}

/// A window where the phone sat still: put down, then picked up.
struct MotionRest: Equatable, Sendable {
    var start: Date
    var end: Date
    /// False when the run is still open, so the wake time is only "as of now".
    var closed: Bool
    /// Movement inside the rest that was too short to end it. Time here is
    /// awake time inside the sleep, not sleep.
    var awake: [AwakeSpan] = []

    var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

    var awakeTime: TimeInterval { awake.reduce(0) { $0 + $1.duration } }
}

/// Phone-at-rest detection, independent of Core Motion so it can be checked
/// against fixed samples.
enum RestRuns {
    /// A night survives this much real movement in one piece, so a trip to the
    /// bathroom does not throw away the hours slept before it. The movement is
    /// kept as awake time inside the night.
    static let bridge: TimeInterval = 45 * 60
    /// The clock hour a bridged night has to have settled again by. Movement
    /// after it is the morning: getting up and leaving the phone on a table
    /// must end the night, or the stillness of an empty room would read as
    /// more sleep.
    static let bridgeHour = 6
    /// Movement shorter than this is a roll over in bed, not awake time.
    static let shortestAwake: TimeInterval = 5 * 60
    /// Anything shorter is a doze, not a session. A rest this short or longer
    /// is reported and then classified: long evening rests are nights, short
    /// daytime ones are naps.
    static let shortest: TimeInterval = SessionKind.napFloor
    /// The tail of a run this short is not worth reporting.
    static let openTail: TimeInterval = 15 * 60

    /// Motion samples arrive when the activity changes, so each one holds until
    /// the next. Only real motion ends a rest — standing up, walking, driving.
    /// A still or unreadable sample continues it, and a short burst of real
    /// motion is bridged when the rest is a night already underway. Daytime
    /// rests are never bridged: a desk with a walk every half hour stays a
    /// series of short breaks instead of becoming one long "nap".
    static func detect(_ samples: [MotionSample], until end: Date) -> [MotionRest] {
        let ordered = samples.sorted { $0.start < $1.start }
        guard let earliest = ordered.first, earliest.start < end else { return [] }

        var spans: [Span] = []
        for (index, sample) in ordered.enumerated() {
            let next = index + 1 < ordered.count ? ordered[index + 1].start : end
            let stop = min(next, end)
            guard stop > sample.start else { continue }

            if var last = spans.last, last.kind == sample.kind, sample.start <= last.end {
                last.end = max(last.end, stop)
                spans[spans.count - 1] = last
            } else {
                spans.append(Span(start: sample.start, end: stop, kind: sample.kind))
            }
        }

        var runs: [MotionRest] = []
        var open: OpenRun?

        for span in spans {
            switch span.kind {
            case .active:
                // Real motion. The run stays open so the stillness that follows
                // can take it back, unless it has gone on too long to be a
                // waking inside a sleep.
                guard var run = open else { continue }
                guard span.end.timeIntervalSince(run.end) <= bridge else {
                    runs.append(run.rest(until: run.end, closed: true))
                    open = nil
                    continue
                }
                run.broken = true
                open = run
            case .still, .unknown:
                guard let run = open else {
                    open = OpenRun(start: span.start, end: span.end)
                    continue
                }
                // A run that was interrupted continues only when it is a night
                // already underway, the interruption was short, and the phone
                // settled again before the morning.
                let bridged = overnight(run.start)
                    && span.start.timeIntervalSince(run.end) <= bridge
                    && beforeMorning(span.start)
                if run.broken, !bridged {
                    runs.append(run.rest(until: run.end, closed: true))
                    open = OpenRun(start: span.start, end: span.end)
                    continue
                }
                var next = run
                let gap = span.start.timeIntervalSince(run.end)
                if gap >= shortestAwake {
                    next.awake.append(AwakeSpan(start: run.end, end: span.start))
                }
                next.end = span.end
                next.broken = false
                open = next
            }
        }

        if let run = open, run.end.timeIntervalSince(run.start) >= openTail {
            runs.append(run.rest(until: run.end, closed: false))
        }

        return runs.filter { $0.duration >= shortest }
    }

    /// A rest that began in the evening or the small hours is a night already
    /// underway, which is the only rest allowed to bridge real movement.
    private static func overnight(_ start: Date, calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: start)
        return hour >= 19 || hour <= 5
    }

    /// The stillness after a bridged trip out of bed has to begin by 06:00, so
    /// an interruption at midnight and one at 05:30 are both inside the night,
    /// and one at 07:00 is not. The comparison is to the second: 06:00 bridges
    /// and 06:00:01 does not. An evening time is judged against the next
    /// morning's cut-off, which keeps it on the same night.
    private static func beforeMorning(_ date: Date, calendar: Calendar = .current) -> Bool {
        var day = date
        if calendar.component(.hour, from: date) >= 18,
           let tomorrow = calendar.date(byAdding: .day, value: 1, to: date) {
            day = tomorrow
        }
        guard let cutoff = calendar.date(
            bySettingHour: bridgeHour,
            minute: 0,
            second: 0,
            of: day
        ) else {
            return false
        }
        return date <= cutoff
    }

    private struct Span {
        var start: Date
        var end: Date
        var kind: MotionKind
    }

    private struct OpenRun {
        var start: Date
        var end: Date
        var awake: [AwakeSpan] = []
        var broken: Bool = false

        func rest(until end: Date, closed: Bool) -> MotionRest {
            MotionRest(start: start, end: end, closed: closed, awake: awake)
        }
    }
}
