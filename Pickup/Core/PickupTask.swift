import BackgroundTasks
import Foundation
import OSLog

/// Records the first time the phone is picked up after a night, even when the
/// app is not on screen. iOS runs the probe opportunistically after unlock.
enum PickupTask {
    static let identifier = "com.sieradni.pickup.probe"

    private static let log = Logger(subsystem: "com.sieradni.pickup", category: "probe")

    /// Why the last probe could not be booked, if it could not. A submission
    /// fails when the Background fetch mode is missing from Info.plist, and the
    /// probe then quietly never runs; this keeps the reason visible instead.
    private(set) static var scheduleError: Error?

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            let date = Date()
            Task { @MainActor in
                let recorded = Store.shared.recordProbe(date)
                schedule(at: Probe.after(date, recorded: recorded))
            }
            task.setTaskCompleted(success: true)
        }
    }

    /// Aimed at the expected morning, so the probe lands near the actual wake
    /// instead of firing a fixed number of hours into the night.
    static func schedule(at date: Date) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = date
        do {
            try BGTaskScheduler.shared.submit(request)
            scheduleError = nil
        } catch {
            scheduleError = error
            log.error("probe could not be scheduled: \(error.localizedDescription, privacy: .public)")
        }
    }
}
