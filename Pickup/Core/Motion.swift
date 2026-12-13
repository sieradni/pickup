import CoreMotion
import Foundation

/// Phone-at-rest detection from the device's own motion history.
///
/// iOS keeps seven days of activity, so every launch can backfill sessions the
/// app never saw and never has to guess from app usage alone. The rules that
/// turn samples into rests live in `RestRuns`, away from Core Motion.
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
        _ = try? await history(from: now.addingTimeInterval(-120), to: now)
        return state == .granted
    }

    func rests(from start: Date, to end: Date = Date()) async throws -> [MotionRest] {
        guard available else { throw MotionError.unavailable }
        let floor = end.addingTimeInterval(-7 * 24 * 3600)
        let activities = try await history(from: max(start, floor), to: end)
        return RestRuns.detect(activities.map(Self.sample), until: end)
    }

    private static func sample(_ activity: CMMotionActivity) -> MotionSample {
        let kind: MotionKind
        if activity.walking || activity.running || activity.cycling || activity.automotive {
            kind = .active
        } else if activity.stationary {
            kind = .still
        } else {
            kind = .unknown
        }
        return MotionSample(start: activity.startDate, kind: kind)
    }

    private func history(from start: Date, to end: Date) async throws -> [CMMotionActivity] {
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
}

enum MotionError: Error {
    case unavailable
}

/// The store talks to motion through `MotionSource`, so a check can supply a
/// day of rests without a device.
extension MotionClient: MotionSource {}
