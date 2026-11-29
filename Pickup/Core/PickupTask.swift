import BackgroundTasks
import Foundation

/// Records the first time the phone is picked up after a night, even when the
/// app is not on screen. iOS runs the probe opportunistically after unlock.
enum PickupTask {
    static let identifier = "com.sieradni.pickup.probe"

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
        try? BGTaskScheduler.shared.submit(request)
    }
}
