import CoreMotion
import Foundation

/// Phone-at-rest detection from the device's own motion history.
///
/// iOS keeps seven days of activity, so every launch can backfill sessions the
/// app never saw and never has to guess from app usage alone. The rules that
/// turn samples into rests live in `RestRuns`, away from Core Motion.
final class MotionClient {
    private let manager = CMMotionActivityManager()
    private let queue = OperationQueue()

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
        _ = try? await history(from: now.addingTimeInterval(-120), to: now)
        return state == .granted
    }

    func rests(from start: Date, to end: Date, usualBed: Date?) async throws -> [MotionRest] {
        guard available else { throw MotionError.unavailable }
        let floor = max(start, end.addingTimeInterval(-7 * 24 * 3600))
        let samples = try await history(from: floor, to: end)
        return RestRuns.detect(samples, until: end, since: floor, usualBed: usualBed)
    }

    /// The flags are independent, and all of them can be off: that is a phone
    /// moving in a hand, which Core Motion tells apart from having no reading,
    /// where `unknown` is set. A walk it is not sure about is treated as the
    /// phone being handled, so one doubtful reading cannot end a night.
    private static func sample(_ activity: CMMotionActivity) -> MotionSample {
        let kind: MotionKind
        if activity.walking || activity.running || activity.cycling || activity.automotive {
            kind = activity.confidence == .low ? .handled : .active
        } else if activity.stationary {
            kind = .still
        } else if activity.unknown {
            kind = .unknown
        } else {
            kind = .handled
        }
        return MotionSample(start: activity.startDate, kind: kind)
    }

    private func history(from start: Date, to end: Date) async throws -> [MotionSample] {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[MotionSample], Error>) in
            // A week of history is thousands of readings, so it is reduced away
            // from the main queue.
            manager.queryActivityStarting(from: start, to: end, to: queue) { activities, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: (activities ?? []).map(Self.sample))
                }
            }
        }
    }
}

enum MotionError: Error {
    case unavailable
}

/// The store talks to motion through `MotionSource`, so a check can supply a
/// day of rests without a device.
extension MotionClient: MotionSource {}
