import Foundation

enum MotionKind: Equatable, Sendable {
    /// Lying on something.
    case still
    /// Walking, running, cycling or driving.
    case active
    /// Moving, but not going anywhere: the phone is in somebody's hand. This is
    /// what scrolling in bed looks like, and it is not sleep.
    case handled
    /// No reading at all, which is not evidence of anything.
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
    /// True when the history starts inside this rest, so its real beginning is
    /// older than anything the phone still remembers.
    var clipped: Bool = false

    var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

    var awakeTime: TimeInterval { awake.reduce(0) { $0 + $1.duration } }
}

/// Phone-at-rest detection, independent of Core Motion so it can be checked
/// against fixed samples.
///
/// The history is read in three passes. Samples become spans; spans become
/// blocks of stillness with interruptions between them; blocks that belong to
/// one night are joined, and whatever came before the person was really in bed
/// is taken off the front.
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

    /// Stillness shorter than this between two movements is a pause in using
    /// the phone, not a rest: reading a page, or putting it down for a moment.
    static let pause: TimeInterval = 10 * 60
    /// Of a stretch of handling, this much has to be actual handling. A single
    /// shift of the mattress every few minutes is not somebody on their phone.
    static let handledShare = 0.4
    /// Nobody holds a phone this long without the reading changing once, so a
    /// longer unbroken stretch is a sensor that is unsure, not a hand.
    static let longestHold: TimeInterval = 90 * 60
    /// The stillness that has to follow a look at the phone in the morning for
    /// it to have been a lie-in rather than the end of the night.
    static let lieIn: TimeInterval = 90 * 60
    /// The first stillness of a night shorter than this, followed by more use
    /// of the phone, was not sleep yet.
    static let settling: TimeInterval = 30 * 60
    /// Stillness this long is sleep whenever it started.
    static let certain: TimeInterval = 3 * 3600
    /// Without a usual bedtime to compare with, an interrupted rest that began
    /// before this hour was the evening.
    static let eveningHour = 21
    /// How far before the usual bedtime a night may begin.
    static let early: TimeInterval = 60 * 60
    /// How far past that point stillness that began earlier has to last.
    static let deep: TimeInterval = 90 * 60
    /// Lying awake with the phone lasts longer than a trip out of bed. A night
    /// that has already held real sleep survives this much of it, as long as
    /// the phone never went anywhere.
    static let sleepless: TimeInterval = 90 * 60

    /// Motion samples arrive when the activity changes, so each one holds until
    /// the next. Going somewhere always interrupts a rest; holding the phone
    /// interrupts it once it is long enough to be use. A night already underway
    /// takes a short interruption back as awake time. Daytime rests never do: a
    /// desk with a walk every half hour stays a series of short breaks instead
    /// of becoming one long "nap".
    ///
    /// `usualBed` is any date carrying the usual bedtime as its clock time.
    /// `since` is where the history begins, so a rest already under way there
    /// is marked as clipped.
    static func detect(
        _ samples: [MotionSample],
        until end: Date,
        since: Date? = nil,
        usualBed: Date? = nil
    ) -> [MotionRest] {
        let spans = merged(samples, until: end)
        guard let first = spans.first else { return [] }
        let breaks = interruptions(in: spans)
        let blocks = stillness(from: first.start, to: end, around: breaks)

        var rests: [MotionRest] = []
        var run: Run?
        for block in blocks {
            guard var open = run else {
                run = Run(blocks: [block])
                continue
            }
            if continues(open, with: block, breaks: breaks) {
                open.blocks.append(block)
                run = open
            } else {
                rests += open.rests(until: end, usualBed: usualBed)
                run = Run(blocks: [block])
            }
        }
        if let run { rests += run.rests(until: end, usualBed: usualBed) }

        return rests
            .filter { $0.duration >= shortest }
            .map { rest in
                guard let since, rest.start <= first.start else { return rest }
                // Only a rest that opens the history can have begun before it.
                var clipped = rest
                clipped.clipped = first.start.timeIntervalSince(since) < 12 * 3600
                return clipped
            }
    }

    // MARK: - Passes

    /// Samples as spans that hold until the next one, neighbours of the same
    /// kind joined.
    private static func merged(_ samples: [MotionSample], until end: Date) -> [Span] {
        let ordered = samples.sorted { $0.start < $1.start }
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
        return settledDoubts(in: spans)
    }

    /// Hours of one unsure reading say nothing by themselves, so they are read
    /// from what came before: a phone lying still in the evening is still lying
    /// there, and one that was moving has not been put down yet. Without this a
    /// phone switched off all afternoon would begin its night at lunch.
    private static func settledDoubts(in spans: [Span]) -> [Span] {
        var result: [Span] = []
        for var span in spans {
            let unsure = span.kind == .unknown || span.kind == .handled
            if unsure, span.duration >= longestHold {
                let resting = result.last.map { $0.kind == .still || $0.kind == .unknown } ?? false
                if !resting {
                    span.kind = .handled
                } else if span.kind == .handled, overnight(span.start) {
                    span.kind = .unknown
                }
            }
            result.append(span)
        }
        return result
    }

    /// Movement grouped into interruptions: movements with only a pause between
    /// them are one. Going somewhere always counts; handling alone counts once
    /// it is long enough, and mostly handling.
    private static func interruptions(in spans: [Span]) -> [Break] {
        var groups: [Break] = []
        for span in spans where span.kind == .active || span.kind == .handled {
            if var last = groups.last, span.start.timeIntervalSince(last.end) < pause {
                last.end = span.end
                last.moving += span.duration
                last.travelled = last.travelled || span.kind == .active
                groups[groups.count - 1] = last
            } else {
                groups.append(
                    Break(
                        start: span.start,
                        end: span.end,
                        moving: span.duration,
                        travelled: span.kind == .active
                    )
                )
            }
        }
        return groups.filter { group in
            if group.travelled { return true }
            return group.duration >= shortestAwake && group.moving >= group.duration * handledShare
        }
    }

    /// What is left between the interruptions.
    private static func stillness(from start: Date, to end: Date, around breaks: [Break]) -> [Block] {
        var blocks: [Block] = []
        var cursor = start
        for stop in breaks {
            if stop.start > cursor { blocks.append(Block(start: cursor, end: stop.start)) }
            cursor = max(cursor, stop.end)
        }
        if end > cursor { blocks.append(Block(start: cursor, end: end)) }
        return blocks
    }

    /// Whether the stillness after an interruption is more of the same night.
    private static func continues(_ run: Run, with block: Block, breaks: [Break]) -> Bool {
        let gap = block.start.timeIntervalSince(run.end)
        guard overnight(run.start) else { return false }
        let travelled = breaks.contains {
            $0.travelled && $0.start < block.start && $0.end > run.end
        }
        if beforeMorning(block.start) {
            if gap <= bridge { return true }
            let slept = run.end.timeIntervalSince(run.start) >= sleepless
            return !travelled && slept && gap <= sleepless
        }
        // After six, a look at the phone followed by a long stillness is an
        // alarm put off and a lie-in. Getting up is a walk, and a walk ends it.
        return !travelled && gap <= bridge && block.duration >= lieIn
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

    /// Whether a block of stillness reaches into the night, going by the usual
    /// bedtime or, when there is none, the evening hour. Starting early is fine
    /// as long as it goes on: ninety minutes past that point is sleep, and
    /// forty minutes that ended before it is a film.
    private static func reachesNight(_ block: Block, usualBed: Date?) -> Bool {
        let begins = Stats.minuteOfNight(block.start)
        // Noon to 18:00 is the end of the axis, and no night starts there.
        guard begins < 18 * 60 else { return false }
        let opens = usualBed.map { Stats.minuteOfNight($0) - early / 60 }
            ?? Double((eveningHour - 18) * 60)
        return begins >= opens || begins + block.duration / 60 >= opens + deep / 60
    }

    // MARK: - Pieces

    private struct Span {
        var start: Date
        var end: Date
        var kind: MotionKind

        var duration: TimeInterval { end.timeIntervalSince(start) }
    }

    private struct Block {
        var start: Date
        var end: Date

        var duration: TimeInterval { end.timeIntervalSince(start) }
    }

    private struct Break {
        var start: Date
        var end: Date
        /// How much of it was movement rather than a pause between movements.
        var moving: TimeInterval
        /// Whether the phone went anywhere.
        var travelled: Bool

        var duration: TimeInterval { end.timeIntervalSince(start) }
    }

    /// Blocks of stillness that belong to one rest.
    private struct Run {
        var blocks: [Block]

        var start: Date { blocks[0].start }
        var end: Date { blocks[blocks.count - 1].end }

        /// The rest these blocks make, and any stillness at the front that was
        /// the evening rather than the night, reported on its own.
        func rests(until now: Date, usualBed: Date?) -> [MotionRest] {
            var kept = blocks
            var result: [MotionRest] = []
            while kept.count > 1, !asleep(kept[0], usualBed: usualBed) {
                let evening = kept.removeFirst()
                result.append(MotionRest(start: evening.start, end: evening.end, closed: true))
            }
            var awake: [AwakeSpan] = []
            for (before, after) in zip(kept, kept.dropFirst()) {
                let span = AwakeSpan(start: before.end, end: after.start)
                if span.duration >= RestRuns.shortestAwake { awake.append(span) }
            }
            result.append(
                MotionRest(
                    start: kept[0].start,
                    end: end,
                    closed: finished(by: now),
                    awake: awake
                )
            )
            return result
        }

        private func asleep(_ block: Block, usualBed: Date?) -> Bool {
            if block.duration >= RestRuns.certain { return true }
            return block.duration >= RestRuns.settling
                && RestRuns.reachesNight(block, usualBed: usualBed)
        }

        /// A rest is over once something interrupted it and it can no longer be
        /// taken back: a night left at 03:10 is still open at 03:20.
        private func finished(by now: Date) -> Bool {
            guard end < now else { return false }
            guard RestRuns.overnight(start) else { return true }
            return now.timeIntervalSince(end) > RestRuns.bridge || !RestRuns.beforeMorning(now)
        }
    }
}
