#if DEBUG
import Foundation

/// A log to look at, for the screenshot tour. Nights come through the same
/// detection as real ones, from a motion history made up here. It lives in a
/// temporary folder and is not part of a release build.
@MainActor
enum Demo {
    /// `-demo first` is a first launch; `-demo late` is an app opened in the
    /// afternoon after days of not being opened.
    static func store(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> Store? {
        guard let flag = arguments.firstIndex(of: "-demo"), flag + 1 < arguments.count else { return nil }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("demo-\(UUID().uuidString)", isDirectory: true)
        let first = arguments[flag + 1] == "first"
        let store = Store(
            folder: folder,
            schedule: { _ in },
            motion: DemoMotion(state: first ? .unknown : .granted, rests: first ? [] : week())
        )
        if !first { history(in: store) }
        return store
    }

    private static func at(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .day, value: day, to: calendar.startOfDay(for: Date())) ?? Date()
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: start) ?? start
    }

    /// What was on the log before the last week: short, late and good nights,
    /// some afternoon naps and one day with nothing.
    private static func history(in store: Store) {
        for day in 8...34 where day != 12 {
            let late = day % 6 == 0
            store.save(NightDraft(
                bedtime: late ? at(-day, 1, 20) : at(-day - 1, 22, 40 + day % 4 * 5),
                wake: at(-day, day % 5 == 0 ? 5 : 7, day % 7 * 6)
            ))
            if day % 7 == 2 {
                store.save(NightDraft(bedtime: at(-day, 14, 10), wake: at(-day, 15, 0)))
            }
        }
    }

    /// The motion history of the last days, with a waking last night and a
    /// still hour this morning.
    private static func week() -> [MotionRest] {
        var rests = (1...5).map { day in
            MotionRest(start: at(-day - 1, 23, day * 7), end: at(-day, 7, 5 + day * 6), closed: true)
        }
        rests.append(MotionRest(
            start: at(-1, 23, 4),
            end: at(0, 7, 12),
            closed: true,
            awake: [AwakeSpan(start: at(0, 3, 10), end: at(0, 3, 32))]
        ))
        rests.append(MotionRest(start: at(0, 10, 40), end: at(0, 11, 50), closed: true))
        return rests
    }
}

private final class DemoMotion: MotionSource {
    private(set) var state: MotionState
    private let history: [MotionRest]

    init(state: MotionState, rests: [MotionRest]) {
        self.state = state
        history = rests
    }

    var available: Bool { true }

    func request() async -> Bool {
        state = .granted
        return true
    }

    func rests(from start: Date, to end: Date, usualBed: Date?) async throws -> [MotionRest] {
        history.filter { $0.end > start && $0.end <= end }
    }
}
#endif
