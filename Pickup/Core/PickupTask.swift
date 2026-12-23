import BackgroundTasks
import Foundation
import OSLog

/// Records the night while the app is closed: it reads the motion history the
/// phone kept, so nobody has to open the app in the morning. iOS decides when
/// it runs; whatever it misses is read the next time the app is opened.
enum PickupTask {
    static let identifier = "com.sieradni.pickup.probe"

    private static let log = Logger(subsystem: "com.sieradni.pickup", category: "probe")

    /// Why the last probe could not be booked, if it could not. A submission
    /// fails when the Background fetch mode is missing from Info.plist, and the
    /// probe then quietly never runs; this keeps the reason visible instead.
    private(set) static var scheduleError: Error?

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            let date = Date()
            // Booked before anything else runs: if the system cuts this short,
            // the next look is already on the calendar.
            schedule(at: Probe.after(date, recorded: false))
            let work = Task { @MainActor in
                let store = Store.shared
                let recorded = await store.probe(date)
                // Reported exactly once, and only when the night is on disk.
                // Saying so any earlier lets the phone suspend the app halfway
                // through reading its motion history.
                guard !Task.isCancelled else {
                    task.setTaskCompleted(success: false)
                    return
                }
                schedule(at: Probe.following(date, recorded: recorded, sessions: store.sessions))
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { work.cancel() }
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
