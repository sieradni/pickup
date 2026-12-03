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

/// A window where the phone sat still: put down, then picked up.
struct MotionRest: Equatable, Sendable {
    var start: Date
    var end: Date
    /// False when the run is still open, so the wake time is only "as of now".
    var closed: Bool

    var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
}

/// Phone-at-rest detection, independent of Core Motion so it can be checked
/// against fixed samples.
enum RestRuns {
    /// A rest survives this much non-still noise in one piece.
    static let bridge: TimeInterval = 60 * 60
    /// Anything shorter is a doze, not a session. A rest this short or longer
    /// is reported and then classified: long evening rests are nights, short
    /// daytime ones are naps.
    static let shortest: TimeInterval = SessionKind.napFloor
    /// The tail of a run this short is not worth reporting.
    static let openTail: TimeInterval = 15 * 60

    /// Motion samples arrive when the activity changes, so each one holds until
    /// the next. Only real motion ends a rest — standing up, walking, driving.
    /// A still or unreadable sample continues it.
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
        var open: (start: Date, end: Date)?

        for span in spans {
            switch span.kind {
            case .active:
                if let run = open {
                    runs.append(MotionRest(start: run.start, end: run.end, closed: true))
                    open = nil
                }
            case .still, .unknown:
                if let run = open, span.start.timeIntervalSince(run.end) <= bridge {
                    open = (run.start, span.end)
                } else {
                    if let run = open {
                        runs.append(MotionRest(start: run.start, end: run.end, closed: true))
                    }
                    open = (span.start, span.end)
                }
            }
        }

        if let run = open, run.end.timeIntervalSince(run.start) >= openTail {
            runs.append(MotionRest(start: run.start, end: run.end, closed: false))
        }

        return runs.filter { $0.duration >= shortest }
    }

    private struct Span {
        var start: Date
        var end: Date
        var kind: MotionKind
    }
}
