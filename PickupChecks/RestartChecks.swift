import Foundation
import XCTest

/// What a deletion, an import and a relaunch have to agree on: a removed
/// session stays removed, a correction stays correctable, and the row on disk
/// keeps the identity its Health samples were written under.
final class RestartChecks: XCTestCase {
    private var folder: URL!
    private var calendar: Calendar { .current }

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PickupRestart-\(UUID().uuidString)", isDirectory: true)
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

    /// The same folder opened afresh, which is what a relaunch sees.
    @MainActor
    private func open() -> Store {
        let store = Store(folder: folder, schedule: { _ in }, notifier: QuietNotifier())
        store.load()
        store.setHaptics(false)
        return store
    }

    // MARK: - Deleted stays deleted

    @MainActor
    func testADeletedNightDoesNotComeBackAtTheNextLaunch() {
        let store = open()
        let night = SleepSession(bedtime: at(-2, 23), wake: at(-1, 7), source: .pickup)
        store.restore(night)
        XCTAssertEqual(store.sessions.count, 1)

        store.delete(night.id)
        XCTAssertTrue(store.sessions.isEmpty)

        // What motion or Health sees again is the same window under a new id.
        let detectedAgain = SleepSession(bedtime: night.bedtime, wake: night.wake, source: .pickup)
        XCTAssertTrue(store.isIgnored(detectedAgain))

        let relaunched = open()
        XCTAssertTrue(relaunched.sessions.isEmpty, "an import brought a deleted night back")
        XCTAssertTrue(relaunched.isIgnored(detectedAgain))
    }

    @MainActor
    func testUndoRestoresTheSessionAndForgetsTheDeletion() {
        let store = open()
        let night = SleepSession(bedtime: at(-2, 23), wake: at(-1, 7), source: .pickup)
        store.restore(night)
        store.delete(night.id)
        XCTAssertEqual(store.undoLabel, "Session deleted")

        store.undoLastChange()

        XCTAssertEqual(store.sessions.map(\.id), [night.id])
        XCTAssertNil(store.undoLabel)
        XCTAssertFalse(
            store.isIgnored(SleepSession(bedtime: night.bedtime, wake: night.wake, source: .pickup)),
            "putting a session back must undo the deletion, not leave it blocked"
        )
    }

    @MainActor
    func testReplacingASessionIsNotADeletion() {
        let store = open()
        let detected = SleepSession(bedtime: at(-2, 23), wake: at(-1, 7), source: .pickup)
        store.restore(detected)

        let corrected = NightDraft(bedtime: at(-2, 22, 45), wake: at(-1, 7, 10))
        XCTAssertEqual(store.save(corrected, replacingOverlap: true), .saved)
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.undoLabel, "Session replaced")

        // A corrected window is still an import's to refine: it was corrected,
        // not rejected.
        XCTAssertFalse(
            store.isIgnored(SleepSession(bedtime: corrected.bedtime, wake: corrected.wake, source: .health))
        )
    }

    @MainActor
    func testUndoOfAReplacementPutsTheOldSessionBack() {
        let store = open()
        let detected = SleepSession(bedtime: at(-2, 23), wake: at(-1, 7), source: .pickup)
        store.restore(detected)

        let corrected = NightDraft(bedtime: at(-2, 22, 45), wake: at(-1, 7, 10))
        XCTAssertEqual(store.save(corrected, replacingOverlap: true), .saved)
        store.undoLastChange()

        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.sessions.first?.bedtime, detected.bedtime)
        XCTAssertEqual(store.sessions.first?.wake, detected.wake)
    }

    // MARK: - Identity

    func testAnImportKeepsTheIdentityOfTheRowOnDisk() {
        let onDisk = SleepSession(bedtime: at(-1, 23), wake: at(0, 6, 30), source: .pickup)
        let imported = SleepSession(
            bedtime: at(-1, 23, 10),
            wake: at(0, 7),
            asleep: 7 * 3600,
            source: .health,
            stages: [Stage(kind: .deep, start: at(-1, 23, 10), end: at(0, 1))]
        )
        let merged = SleepMerge.adopting(onDisk, imported)

        XCTAssertEqual(merged.id, onDisk.id, "Health samples are keyed by this id")
        XCTAssertEqual(merged.source, .health)
        XCTAssertEqual(merged.stages.count, 1, "Health still knows the stages")
    }

    // MARK: - Inferred sessions

    @MainActor
    func testANightTheAppClosedIsOfferedForReview() {
        let store = open()
        store.toggleSleep()
        guard let bedtime = store.tracking.bedtime else {
            return XCTFail("no live session")
        }
        let wake = bedtime.addingTimeInterval(8 * 3600)
        store.closeRunning(at: wake)
        store.tick(wake)

        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.sessions.first?.source, .pickup)
        XCTAssertEqual(store.sessions.first?.reviewed, false)
        XCTAssertEqual(store.pendingReview?.id, store.sessions.first?.id)
    }

    // MARK: - A press left running

    func testAForgottenPressIsClosedAtTheUsualWake() {
        let history = (1...4).map { offset in
            SleepSession(bedtime: at(-offset, 23), wake: at(-offset + 1, 7), source: .pickup)
        }
        let bedtime = at(-1, 23)
        // Found the next evening, nineteen hours later.
        let recovery = SessionRecovery.resolve(
            bedtime: bedtime,
            now: at(0, 18),
            sessions: history,
            goalHours: 8
        )
        XCTAssertEqual(recovery, .closed(at(0, 7)))
    }

    func testAPressThatCannotMakeANightIsDiscarded() {
        let history = (1...4).map { offset in
            SleepSession(bedtime: at(-offset, 23), wake: at(-offset + 1, 7), source: .pickup)
        }
        // Started at 14:00: the usual 07:00 wake would make a seventeen hour
        // night, which is no night at all.
        XCTAssertEqual(
            SessionRecovery.resolve(
                bedtime: at(-1, 14),
                now: at(0, 7, 30),
                sessions: history,
                goalHours: 8
            ),
            .discarded
        )
    }

    func testAShortSessionIsLeftRunning() {
        XCTAssertEqual(
            SessionRecovery.resolve(bedtime: at(0, 1), now: at(0, 5), sessions: [], goalHours: 8),
            Recovery.none
        )
    }

    // MARK: - Gaps

    func testAGapBetweenAppOpensIsNeverANap() {
        XCTAssertNil(SessionRules.gap(from: at(0, 10), to: at(0, 11, 45)))
        XCTAssertNil(SessionRules.gap(from: at(0, 14), to: at(0, 14, 30)))
        XCTAssertEqual(SessionRules.gap(from: at(-1, 23), to: at(0, 7))?.kind, .night)
    }
}
