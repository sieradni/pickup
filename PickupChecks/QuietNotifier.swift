/// A notifier that says nothing. The real notification centre only exists
/// inside an app, and these checks run without one.
final class QuietNotifier: SleepNotifier {
    func request() async -> Bool { false }
    func allowed() async -> Bool { false }
    func send(_ summary: MorningSummary) async {}
    func clear() {}
}
