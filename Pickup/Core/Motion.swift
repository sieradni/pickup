import CoreMotion
import Foundation

enum MotionState: String, Sendable {
    case unknown
    case granted
    case denied
    case unavailable
}

/// A window where the phone sat still: put down, then picked up.
struct MotionRest: Sendable, Equatable {
    var start: Date
    var end: Date
    /// False when the run is still open, so the wake time is only "as of now".
    var closed: Bool

    var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
}

/// Phone-at-rest detection from the device's own motion history.
///
/// iOS keeps seven days of activity, so every launch can backfill nights the
/// app never saw and never has to guess from app usage alone.
final class MotionClient {
    private let manager = CMMotionActivityManager()

    var available: Bool { CMMotionActivityManager.isActivityAvailable() }

    var state: MotionState {
        guard available else { return .unavailable }
        switch CMMotionActivityManager.authorizationStatus() {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .unknown
        @unknown default: return .unknown
        }
    }

    /// A short history query; this is also what raises the permission prompt.
    func request() async -> Bool {
        guard available else { return false }
        let now = Date()
        _ = try? await samples(from: now.addingTimeInterval(-120), to: now)
        return state == .granted
    }

    func rests(from start: Date, to end: Date = Date()) async throws -> [MotionRest] {
        guard available else { throw MotionError.unavailable }
        let floor = end.addingTimeInterval(-7 * 24 * 3600)
        let samples = try await samples(from: max(start, floor), to: end)
        return Self.rests(from: samples, until: end)
    }

    private func samples(from start: Date, to end: Date) async throws -> [CMMotionActivity] {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[CMMotionActivity], Error>) in
            manager.queryActivityStarting(from: start, to: end, to: .main) { activities, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: activities ?? [])
                }
            }
        }
    }

    // MARK: - Runs

    private enum Busy {
        case still
        case active
        case unknown
    }

    private struct Span {
        var start: Date
        var end: Date
        var kind: Busy
    }

    private static func busy(_ activity: CMMotionActivity) -> Busy {
        if activity.walking || activity.running || activity.cycling || activity.automotive {
            return .active
        }
        return activity.stationary ? .still : .unknown
    }

    /// Bridges the small movements of a night in bed, and only a real one ends
    /// a rest: standing up, walking, or leaving in a car.
    static func rests(from samples: [CMMotionActivity], until end: Date) -> [MotionRest] {
        let ordered = samples.sorted { $0.startDate < $1.startDate }
        guard let earliest = ordered.first, earliest.startDate < end else { return [] }

        var spans: [Span] = []
        for (index, sample) in ordered.enumerated() {
            let next = index + 1 < ordered.count ? ordered[index + 1].startDate : end
            let stop = min(next, end)
            guard stop > sample.startDate else { continue }

            let kind = busy(sample)
            if var last = spans.last, same(last.kind, kind), sample.startDate.timeIntervalSince(last.end) <= 60 {
                last.end = max(last.end, stop)
                spans[spans.count - 1] = last
            } else {
                spans.append(Span(start: sample.startDate, end: stop, kind: kind))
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
                guard let run = open else {
                    open = (span.start, span.end)
                    continue
                }
                if span.start.timeIntervalSince(run.end) <= 3600 {
                    open = (run.start, span.end)
                } else {
                    runs.append(MotionRest(start: run.start, end: run.end, closed: true))
                    open = (span.start, span.end)
                }
            }
        }

        if let run = open, run.end.timeIntervalSince(run.start) >= 30 * 60 {
            runs.append(MotionRest(start: run.start, end: run.end, closed: false))
        }
        return runs.filter { $0.duration >= 2.5 * 3600 }
    }

    private static func same(_ a: Busy, _ b: Busy) -> Bool {
        switch (a, b) {
        case (.still, .still), (.active, .active), (.unknown, .unknown): return true
        default: return false
        }
    }
}

enum MotionError: Error {
    case unavailable
}
