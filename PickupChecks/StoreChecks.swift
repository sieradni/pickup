import Foundation
import XCTest

/// A wake day is a sequence of sessions — a night and any number of naps — so
/// the store must keep every one of them as its own record, persisted, editable
/// and deletable, across saves and across a relaunch.
final class StoreChecks: XCTestCase {
    private var folder: URL!
    private var calendar: Calendar { .current }

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PickupChecks-\(UUID().uuidString)", isDirectory: true)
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

    /// The same folder opened afresh, which is what a relaunch sees. The probe
    /// scheduler is not part of what is being checked.
    @MainActor
    private func open(clock: @escaping () -> Date = { Date() }) -> Store {
        let store = Store(folder: folder, schedule: { _ in }, notifier: QuietNotifier(), clock: clock)
        store.load()
        store.setHaptics(false)
        return store
    }

    private func draft(_ bed: Date, _ wake: Date, kind: SessionKind? = nil) -> NightDraft {
        NightDraft(bedtime: bed, wake: wake, kind: kind)
    }

    /// A night, then a nap later the same day: two records, one day, both
    /// counted.
    @MainActor
    func testANapAfterANightIsASecondPersistedSession() {
        let store = open()
        XCTAssertEqual(store.save(draft(at(-2, 23), at(-1, 7))), .saved)
        XCTAssertEqual(store.save(draft(at(-1, 13), at(-1, 13, 30))), .saved)

        let day = at(-1, 0)
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(store.sessionsOn(day).map(\.kind), [.night, .nap])
        XCTAssertEqual(store.sleepDay(day)?.asleep ?? 0, 8.5 * 3600, accuracy: 1)
        XCTAssertEqual(store.sleepDay(day)?.naps.count, 1)

        let relaunched = open()
        XCTAssertEqual(relaunched.sessions.count, 2)
        XCTAssertEqual(relaunched.sessionsOn(day).map(\.id), store.sessionsOn(day).map(\.id))
        XCTAssertEqual(relaunched.sleepDay(day)?.asleep ?? 0, 8.5 * 3600, accuracy: 1)
    }

    /// Two naps and a night on one day: all three kept, listed oldest first,
    /// edited one at a time, deleted one at a time, and no fourth copy of a
    /// session that is already there.
    @MainActor
    func testTwoNapsAndANightStaySeparateAndEditable() {
        let store = open()
        XCTAssertEqual(store.save(draft(at(-2, 23), at(-1, 7))), .saved)
        XCTAssertEqual(store.save(draft(at(-1, 13), at(-1, 13, 30))), .saved)
        XCTAssertEqual(store.save(draft(at(-1, 16), at(-1, 16, 45))), .saved)

        let day = at(-1, 0)
        let ordered = store.sessionsOn(day)
        XCTAssertEqual(ordered.count, 3)
        XCTAssertEqual(ordered.map(\.kind), [.night, .nap, .nap])
        XCTAssertEqual(ordered.map(\.bedtime), ordered.map(\.bedtime).sorted())

        let napOne = ordered[1]
        let napTwo = ordered[2]

        // The same window saved again is a conflict, not a fourth session.
        XCTAssertEqual(store.save(draft(napTwo.bedtime, napTwo.wake)), .conflict(day: day))
        XCTAssertEqual(store.sessions.count, 3)

        // Correcting one nap leaves the night and the other nap alone.
        store.setWake(napOne.id, to: at(-1, 13, 40))
        XCTAssertEqual(store.session(napOne.id)?.asleep ?? 0, 40 * 60, accuracy: 1)
        XCTAssertEqual(store.session(napTwo.id)?.asleep ?? 0, 45 * 60, accuracy: 1)
        XCTAssertEqual(store.session(napTwo.id)?.bedtime, napTwo.bedtime)
        let correctedTotal: TimeInterval = 33_900
        XCTAssertEqual(store.sleepDay(day)?.asleep ?? 0, correctedTotal, accuracy: 1)

        // The correction is on disk, and deleting one nap keeps the rest.
        let relaunched = open()
        XCTAssertEqual(relaunched.session(napOne.id)?.wake, at(-1, 13, 40))
        relaunched.delete(napTwo.id)
        XCTAssertEqual(relaunched.sessions.count, 2)
        XCTAssertNotNil(relaunched.session(napOne.id))
        XCTAssertNil(relaunched.session(napTwo.id))
        let keptTotal: TimeInterval = 31_200
        XCTAssertEqual(relaunched.sleepDay(day)?.asleep ?? 0, keptTotal, accuracy: 1)
        XCTAssertEqual(open().sessions.count, 2)
    }

    /// A session that is still running is remembered through backgrounding and
    /// a relaunch, and once it is finished it is neither reopened nor recorded
    /// twice.
    @MainActor
    func testALiveSessionSurvivesRelaunchAndIsNeverReopened() async {
        let first = open()
        XCTAssertEqual(first.save(draft(at(-2, 23), at(-1, 7))), .saved)
        first.toggleSleep()
        XCTAssertTrue(first.sleeping)
        guard let bedtime = first.tracking.bedtime else {
            return XCTFail("the session that was started is not live")
        }
        first.noteBackground()

        let second = open()
        XCTAssertTrue(second.sleeping, "the live session was lost across a relaunch")
        XCTAssertEqual(
            second.tracking.bedtime?.timeIntervalSince1970 ?? 0,
            bedtime.timeIntervalSince1970,
            accuracy: 0.001
        )
        XCTAssertEqual(second.sessions.count, 1, "a running session must not be recorded as finished")

        // Finishing it hours later writes exactly one session.
        let later = open(clock: { bedtime.addingTimeInterval(8 * 3600) })
        later.toggleSleep()
        XCTAssertFalse(later.sleeping)
        XCTAssertEqual(later.sessions.count, 2)
        XCTAssertEqual(later.sessions.filter { $0.bedtime == bedtime }.count, 1)

        let third = open()
        XCTAssertFalse(third.sleeping)
        XCTAssertEqual(third.sessions.count, 2)
        third.load()
        XCTAssertEqual(third.sessions.count, 2, "loading again duplicated a session")
        XCTAssertEqual(third.sessions.filter { $0.bedtime == bedtime }.count, 1)

        // A refresh after the finish has nothing left to close. Motion is off
        // so the check does not wait on a device query.
        await third.setMotionRead(false)
        third.noteBackground()
        await third.refresh()
        XCTAssertFalse(third.sleeping)
        XCTAssertEqual(third.sessions.count, 2, "a finished session was reopened")
    }

    /// Pressing Sleep and taking it back is not a twenty minute nap.
    @MainActor
    func testAPressTakenBackRecordsNothing() {
        var time = at(-1, 14)
        let store = open(clock: { time })
        store.toggleSleep()
        XCTAssertTrue(store.justStarted)

        time = time.addingTimeInterval(3 * 60)
        store.tick(time)
        store.toggleSleep()

        XCTAssertFalse(store.sleeping)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(open().sessions.isEmpty)
    }

    /// A session the app recorded on its own is offered exactly once: until it
    /// is accepted or corrected, then never again, including after a relaunch.
    @MainActor
    func testAnAutoAddedSessionIsOfferedOnceAndThenReviewed() {
        let store = open()
        let wake = Date().addingTimeInterval(-2 * 3600)
        let auto = SleepSession(
            bedtime: wake.addingTimeInterval(-8 * 3600),
            wake: wake,
            source: .pickup
        )
        store.restore(auto)

        XCTAssertEqual(store.pendingReview?.id, auto.id)
        store.markReviewed(auto.id)
        XCTAssertNil(store.pendingReview)
        XCTAssertEqual(store.session(auto.id)?.bedtime, auto.bedtime)
        XCTAssertEqual(store.session(auto.id)?.source, .pickup)

        let relaunched = open()
        XCTAssertEqual(relaunched.session(auto.id)?.reviewed, true)
        XCTAssertNil(relaunched.pendingReview)
    }

    /// Only the latest automatic session asks. Accepting it clears the banner
    /// instead of handing it to an older night imported at the same time.
    @MainActor
    func testOnlyTheLatestAutomaticSessionAsksToBeReviewed() {
        let store = open()
        let newer = Date().addingTimeInterval(-2 * 3600)
        let older = Date().addingTimeInterval(-26 * 3600)
        let latest = SleepSession(
            bedtime: newer.addingTimeInterval(-8 * 3600),
            wake: newer,
            source: .health
        )
        let earlier = SleepSession(
            bedtime: older.addingTimeInterval(-8 * 3600),
            wake: older,
            source: .health
        )
        store.restore(latest)
        store.restore(earlier)

        XCTAssertEqual(store.pendingReview?.id, latest.id)
        store.markReviewed(latest.id)
        XCTAssertNil(store.pendingReview, "an older import must not take over the banner")
        XCTAssertEqual(store.session(earlier.id)?.reviewed, false, "the newer check changed no other session")
    }

    /// A session typed in by hand is already looked at, so nothing nags about it.
    @MainActor
    func testSavingASessionMarksItReviewed() {
        let store = open()
        XCTAssertEqual(store.save(draft(at(-2, 23), at(-1, 7))), .saved)

        XCTAssertEqual(store.sessions.first?.reviewed, true)
        XCTAssertNil(store.pendingReview)
    }

    /// The day's own totals come from summing its sessions, whatever mix they
    /// are: this is the invariant the checks enforce on a multi-session day.
    func testADaySumsEverySessionItHolds() {
        let day = at(-1, 0)
        let night = SleepSession(bedtime: at(-2, 23), wake: at(-1, 7), source: .manual)
        let napOne = SleepSession(bedtime: at(-1, 13), wake: at(-1, 13, 30), source: .manual)
        let napTwo = SleepSession(bedtime: at(-1, 16), wake: at(-1, 16, 45), source: .pickup)
        let total: TimeInterval = 33_300

        guard let only = SleepDays.on(day, in: [napTwo, napOne, night]) else {
            return XCTFail("three sessions on one day did not form a day")
        }
        XCTAssertEqual(only.sessions.map(\.id), [night.id, napOne.id, napTwo.id])
        XCTAssertEqual(only.sessions.count, 3)
        XCTAssertEqual(only.naps.count, 2)
        XCTAssertTrue(only.hasNight)
        XCTAssertEqual(only.mainNight?.id, night.id)
        XCTAssertEqual(only.mainNight?.kind, .night)
        XCTAssertEqual(only.asleep, total, accuracy: 1)
        XCTAssertEqual(only.window, only.sessions.reduce(TimeInterval(0)) { $0 + $1.window }, accuracy: 1)
        XCTAssertEqual(only.hours, only.asleep / 3600, accuracy: 0.001)
    }

    /// Many detections can be cleared in one action. Nothing typed in by hand
    /// and nothing imported from Health goes with them, and one undo returns
    /// every removed session.
    @MainActor
    func testDetectedSessionsCanBeClearedInOneAction() {
        let store = open()
        let night = SleepSession(bedtime: at(-2, 22), wake: at(-1, 5), source: .pickup)
        let napOne = SleepSession(bedtime: at(-1, 13), wake: at(-1, 14), source: .pickup)
        let napTwo = SleepSession(bedtime: at(-1, 17), wake: at(-1, 18), source: .pickup)
        let typed = SleepSession(bedtime: at(-3, 23), wake: at(-2, 6), source: .manual)
        let health = SleepSession(bedtime: at(-4, 22), wake: at(-3, 6), source: .health)
        for session in [night, napOne, napTwo, typed, health] { store.restore(session) }

        XCTAssertEqual(store.detected().count, 3)
        XCTAssertEqual(store.detected(kind: .nap).count, 2)
        XCTAssertEqual(store.deleteDetected(kind: .nap), 2)

        XCTAssertNotNil(store.session(night.id))
        XCTAssertNotNil(store.session(typed.id))
        XCTAssertNotNil(store.session(health.id))
        XCTAssertNil(store.session(napOne.id))
        XCTAssertNil(store.session(napTwo.id))

        store.undoLastChange()
        XCTAssertEqual(store.detected(kind: .nap).count, 2)
        XCTAssertEqual(open().sessions.count, 5)
    }
}
