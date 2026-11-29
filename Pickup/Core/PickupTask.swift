import BackgroundTasks

/// Records the first time the phone is picked up after a night, even when the
/// app is not on screen. iOS runs the probe opportunistically after unlock.
enum PickupTask {
    static let identifier = "com.sieradni.pickup.probe"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            let date = Date()
            Task { @MainActor in
                Store.shared.recordProbe(date)
            }
            schedule()
            task.setTaskCompleted(success: true)
        }
    }

    static func schedule() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date().addingTimeInterval(4 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }
}
