import Foundation
import XCTest

/// Real people, not just real windows. Each check is one kind of user living
/// through one kind of day: a new parent up twice a night, a nurse who sleeps
/// after a shift, a student on a 02:00 schedule, a sparse logger, a brand new
/// install. The point is to see what the app does for them and to keep the
/// answer from getting worse. Every date is built from today's midnight, so the
/// assertions hold in any time zone.
final class ScenarioChecks: XCTestCase {
    private let calendar = Calendar.current

    private func at(_ dayOffset: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        let today = calendar.startOfDay(for: Date())
        guard
            let day = calendar.date(byAdding: .day, value: dayOffset, to: today),
            let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
        else {
            XCTFail("could not build a date")
            return Date()
        }
        return date
    }

    // MARK: - A new parent: a night broken twice

    /// Two wakings of half an hour each are awake time inside one night, not
    /// three short sleeps with the hours before each one thrown away.
    func testANightBrokenTwiceStaysOneSession() {
        let samples = [
            MotionSample(start: at(0, 21, 30), kind: .still),
            MotionSample(start: at(1, 0, 10), kind: .active),
            MotionSample(start: at(1, 0, 40), kind: .still),
            MotionSample(start: at(1, 3), kind: .active),
            MotionSample(start: at(1, 3, 25), kind: .still),
            MotionSample(start: at(1, 6, 40), kind: .active)
        ]
        let runs = RestRuns.detect(samples, until: at(1, 7, 30))

        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.start, at(0, 21, 30))
        XCTAssertEqual(runs.first?.end, at(1, 6, 40))
        XCTAssertEqual(runs.first?.awakeTime ?? 0, 55 * 60, accuracy: 1)

        guard let rest = runs.first, let night = SessionRules.session(from: rest) else {
            return XCTFail("the broken night was not recorded")
        }
        XCTAssertEqual(night.kind, .night)
        XCTAssertEqual(night.window, 9 * 3600 + 10 * 60, accuracy: 1)
        XCTAssertEqual(night.asleep, night.window - 55 * 60, accuracy: 1)
        XCTAssertEqual(night.stages.count, 2, "both wakings are inside the night")
        XCTAssertTrue(night.stages.allSatisfy { $0.kind == .awake })
    }

    /// A forty minute nap is below the motion floor on purpose, but the parent
    /// who remembers it can still enter it, and it stays a nap.
    func testAFortyMinuteNapIsLeftToTheEditor() {
        let rest = MotionRest(start: at(0, 13), end: at(0, 13, 40), closed: true)
        XCTAssertNil(SessionRules.session(from: rest))

        let draft = NightDraft(bedtime: at(0, 13), wake: at(0, 13, 40), kind: .nap)
        XCTAssertNil(draft.validate(in: [], now: at(0, 20)))
        let saved = draft.night(existing: nil)
        XCTAssertEqual(saved.kind, .nap)
        XCTAssertEqual(saved.asleep, 40 * 60, accuracy: 1)
    }

    func testAFortyFiveMinuteNapIsDetected() {
        let rest = MotionRest(start: at(0, 13), end: at(0, 13, 45), closed: true)
        XCTAssertEqual(SessionRules.session(from: rest)?.kind, .nap)
        XCTAssertEqual(SessionRules.session(from: rest)?.asleep ?? 0, 45 * 60, accuracy: 1)
    }

    // MARK: - A night-shift worker

    /// The sleep after a night shift starts at 08:30, which motion will not
    /// call a night. The editor has to, or these users have no record at all.
    func testANightShiftSleepIsNotInferredButTheEditorKeepsIt() {
        let rest = MotionRest(start: at(0, 8, 30), end: at(0, 15, 30), closed: true)
        XCTAssertNil(SessionRules.session(from: rest), "a day sleep is not inferred as a night")

        let draft = NightDraft(bedtime: at(0, 8, 30), wake: at(0, 15, 30))
        XCTAssertEqual(draft.kind, .night)
        XCTAssertEqual(draft.window, 7 * 3600, accuracy: 1)
        XCTAssertNil(draft.validate(in: [], now: at(0, 20)))
    }

    /// Once the shift is on record, the guess for the next day is the shift's
    /// own window, not a 23:00 night the user never had.
    func testANightShiftHistorySuggestsItsOwnWindow() {
        let sessions = (1...4).map { offset in
            SleepSession(
                bedtime: at(-offset, 8, 30),
                wake: at(-offset, 15, 30),
                source: .manual
            )
        }
        let options = SleepSuggestions.nightOptions(
            for: at(0, 0),
            sessions: sessions,
            goalHours: 8,
            now: at(0, 20)
        )

        XCTAssertEqual(options.count, 1)
        XCTAssertEqual(options.first?.bedtime, at(0, 8, 30))
        XCTAssertEqual(options.first?.wake, at(0, 15, 30))
        XCTAssertEqual(options.first?.basis, .history(nights: 4))
    }

    // MARK: - An early riser

    /// A phone that moved at 03:30 ended the night there. The rest before it is
    /// a real night, so it must not be thrown away for starting the morning
    /// "too early".
    func testAnEarlyRiserKeepsTheNightThePhoneSaw() {
        let samples = [
            MotionSample(start: at(0, 21), kind: .still),
            MotionSample(start: at(1, 3, 30), kind: .active)
        ]
        let runs = RestRuns.detect(samples, until: at(1, 7))

        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.end, at(1, 3, 30))
        guard let rest = runs.first, let night = SessionRules.session(from: rest) else {
            return XCTFail("the early riser's night was dropped")
        }
        XCTAssertEqual(night.kind, .night)
        XCTAssertEqual(night.asleep, night.window, accuracy: 1)
    }

    /// The same 03:30 wake, seen as an app open instead of as movement, still
    /// keeps the night running: only the phone's own motion, not a glance at
    /// the screen, ends a night before morning.
    func testAnAppOpenAtHalfPastThreeKeepsTheNightRunning() {
        XCTAssertNil(SessionRules.gap(from: at(0, 22), to: at(1, 3, 30)))
        XCTAssertTrue(SessionRules.nightInProgress(from: at(0, 22), to: at(1, 3, 30)))
    }

    /// The small hours are still not morning. A rest that ends at 02:30 is the
    /// phone being checked, and the night after it is not cut short.
    func testARestThatEndsBeforeThreeIsNotANight() {
        let samples = [
            MotionSample(start: at(0, 21), kind: .still),
            MotionSample(start: at(1, 2, 30), kind: .active)
        ]
        let runs = RestRuns.detect(samples, until: at(1, 7))

        XCTAssertEqual(runs.count, 1)
        XCTAssertNil(runs.first.flatMap { SessionRules.session(from: $0) })
    }

    // MARK: - A student on a late schedule

    /// The probe aims at the wake the pattern keeps returning to, so a 10:00
    /// riser is met in the morning instead of at a fixed 07:00.
    func testALateScheduleMovesTheWakeProbe() {
        let sessions = (1...5).map { offset in
            SleepSession(bedtime: at(-offset, 2), wake: at(-offset, 10), source: .pickup)
        }

        XCTAssertEqual(Probe.next(from: at(0, 22), sessions: sessions), at(1, 9, 40))
        XCTAssertTrue(WakeWindow.isMorning(at(0, 9), sessions: sessions))
        XCTAssertFalse(WakeWindow.isMorning(at(0, 3), sessions: sessions))
    }

    // MARK: - Someone who checks the phone all night

    /// Eight sightings inside one night are eight awake stretches, and the
    /// sleep left over is still a positive number.
    func testAFrequentPhoneCheckerNeverGetsNegativeSleep() {
        let night = SleepSession(bedtime: at(0, 22), wake: at(1, 7), source: .pickup)
        let marks = (23...30).map { hour in
            AwakeMark(at: at(hour < 24 ? 0 : 1, hour < 24 ? hour : hour - 24))
        }
        let result = PhoneUse.applying(marks, to: night)

        XCTAssertEqual(result.stages.count, 8)
        XCTAssertEqual(result.asleep, night.window - 8 * 10 * 60, accuracy: 1)
        XCTAssertGreaterThan(result.asleep, 0)
    }

    // MARK: - A sick day

    /// Fourteen hours in bed is a night, not two sessions or nothing, and a day
    /// that long owes no sleep to the goal.
    func testALongSickDayIsOneNightAndOwesNothing() {
        let rest = MotionRest(start: at(0, 20), end: at(1, 10), closed: true)
        guard let night = SessionRules.session(from: rest) else {
            return XCTFail("the long night was dropped")
        }
        XCTAssertEqual(night.kind, .night)
        XCTAssertEqual(night.hours, 14, accuracy: 0.001)
        XCTAssertEqual(
            Stats.debt([night], goalHours: 8, days: 1, now: at(1, 12)),
            0,
            accuracy: 1
        )
    }

    // MARK: - A split sleeper

    /// Two sleeps in one wake day are both kept, and the day adds them up.
    func testASplitSleeperKeepsBothSleeps() {
        let early = SessionRules.session(
            from: MotionRest(start: at(-1, 23), end: at(0, 3), closed: true)
        )
        let late = SessionRules.session(
            from: MotionRest(start: at(0, 5), end: at(0, 8), closed: true)
        )
        guard let early, let late else {
            return XCTFail("a split night was dropped")
        }
        XCTAssertEqual(early.kind, .night)
        XCTAssertEqual(late.kind, .night)

        let day = SleepDays.on(at(0, 12), in: [early, late])
        XCTAssertEqual(day?.sessions.count, 2)
        XCTAssertEqual(day?.asleep ?? 0, 7 * 3600, accuracy: 1)
        XCTAssertEqual(day?.mainNight?.id, early.id)
    }

    // MARK: - A brand new install

    /// Nothing recorded is not the same as a night of no sleep: no regularity,
    /// no efficiency, no debt, no insight invented from zero days.
    func testANewUserHasNoInventedStatistics() {
        XCTAssertNil(Stats.sri([], days: 7, now: at(0, 12)))
        XCTAssertNil(Stats.efficiency([]))
        XCTAssertNil(Stats.shape([]))
        XCTAssertEqual(Stats.dailyAverage([], days: 7, now: at(0, 12)), 0)
        XCTAssertEqual(Stats.coverage([], days: 7, now: at(0, 12)) ?? -1, 0, accuracy: 0.0001)
        XCTAssertEqual(Stats.debt([], goalHours: 8, days: 7, now: at(0, 12)), 0)
        XCTAssertTrue(Insights.build([], goalHours: 8, now: at(0, 12)).isEmpty)
    }

    // MARK: - A sparse logger

    /// Two logged nights out of seven read as two days of good sleep and a
    /// coverage of 2/7. The five empty days are a gap the Log shows, not five
    /// nights of zero sleep dragging the average down.
    func testASparseLogReadsAsTheDaysItHas() {
        let sessions = [
            SleepSession(bedtime: at(-2, 23), wake: at(-1, 7), source: .manual),
            SleepSession(bedtime: at(-7, 23), wake: at(-6, 7), source: .manual)
        ]

        XCTAssertEqual(
            Stats.coverage(sessions, days: 7, now: at(0, 12)) ?? -1,
            2.0 / 7.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            Stats.dailyAverage(sessions, days: 7, now: at(0, 12)),
            8 * 3600,
            accuracy: 1
        )
        XCTAssertEqual(
            Stats.debt(sessions, goalHours: 8, days: 7, now: at(0, 12)),
            0,
            accuracy: 1
        )
    }

    // MARK: - A person who naps every day

    /// A regular night plus a regular nap is still a regular day, and a nap is
    /// never mistaken for the shape of a night.
    func testAConsistentNapperStillScoresRegular() {
        var sessions: [SleepSession] = []
        for offset in 0..<9 {
            sessions.append(
                SleepSession(bedtime: at(-offset - 1, 22, 30), wake: at(-offset, 6, 30), source: .pickup)
            )
            sessions.append(
                SleepSession(bedtime: at(-offset, 13), wake: at(-offset, 13, 30), source: .manual)
            )
        }

        XCTAssertEqual(Stats.sri(sessions, days: 9, now: at(0, 12)) ?? -1, 100, accuracy: 0.001)
        XCTAssertNil(Stats.shape(Stats.napSessions(sessions)), "a nap alone has no night shape")
    }
}

/// What the app does when the phone gives it something unexpected: a log it
/// cannot read, preferences from another version, a goal at the edge.
final class ResilienceChecks: XCTestCase {
    private var folder: URL!
    private var calendar: Calendar { .current }

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PickupScenario-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
        super.tearDown()
    }

    private func at(_ dayOffset: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        let today = calendar.startOfDay(for: Date())
        guard
            let day = calendar.date(byAdding: .day, value: dayOffset, to: today),
            let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
        else {
            XCTFail("could not build a date")
            return Date()
        }
        return date
    }

    @MainActor
    private func open() -> Store {
        let store = Store(folder: folder, schedule: { _ in }, notifier: QuietNotifier())
        store.load()
        return store
    }

    private func draft(_ bed: Date, _ wake: Date) -> NightDraft {
        NightDraft(bedtime: bed, wake: wake)
    }

    /// A log the app cannot read is kept beside the one it writes next, so the
    /// user gets a warning instead of a silent empty history.
    @MainActor
    func testAnUnreadableLogIsKeptBesideNewSessions() throws {
        let log = folder.appendingPathComponent("nights.json")
        try Data("not a log".utf8).write(to: log)

        let store = open()
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.storageIssue, StorageIssue.unreadable)

        let backup = folder.appendingPathComponent("nights.json.unreadable")
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "not a log")

        XCTAssertEqual(store.save(draft(at(-2, 23), at(-1, 7))), .saved)
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(open().sessions.count, 1, "the new session was not written beside the copy")
    }

    /// A versions mismatch in one file must not stop the app or wipe the log.
    @MainActor
    func testCorruptPreferencesDoNotBlockLaunch() throws {
        try Data("{".utf8).write(to: folder.appendingPathComponent("prefs.json"))
        try Data("[]".utf8).write(to: folder.appendingPathComponent("tracking.json"))
        XCTAssertEqual(open().save(draft(at(-2, 23), at(-1, 7))), .saved)

        let store = open()
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.prefs, Preferences())
        XCTAssertFalse(store.sleeping)
        XCTAssertEqual(store.prefs.goalHours, 8, accuracy: 0.001)
    }

    /// The goal is what the ring and the debt are drawn against, so it cannot
    /// be set to a number the screens cannot show.
    @MainActor
    func testTheGoalStaysInsideWhatTheScreensCanShow() {
        let store = open()

        store.setGoal(2)
        XCTAssertEqual(store.prefs.goalHours, 4, accuracy: 0.001)
        store.setGoal(14)
        XCTAssertEqual(store.prefs.goalHours, 10, accuracy: 0.001)
        store.setGoal(7.5)
        XCTAssertEqual(store.prefs.goalHours, 7.5, accuracy: 0.001)
        XCTAssertEqual(open().prefs.goalHours, 7.5, accuracy: 0.001)
    }
}
