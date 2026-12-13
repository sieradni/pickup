import Foundation

/// What the store needs from the phone's motion history. The store takes this
/// rather than the Core Motion client so a check can supply a whole day of
/// rests without a device.
protocol MotionSource: AnyObject {
    var available: Bool { get }
    var state: MotionState { get }
    func request() async -> Bool
    func rests(from start: Date, to end: Date) async throws -> [MotionRest]
}

enum MotionState: String, Sendable {
    case unknown
    case granted
    case denied
    case unavailable
}
