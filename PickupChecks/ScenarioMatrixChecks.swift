import Foundation
import XCTest

/// Archetypes, not one happy desk day. Each check plays a whole timeline — a
/// motion history, a launch, a relaunch from the file it wrote, then an action —
/// against the real store, and asserts what a person would observe: what is in
/// the log, how many naps are counted, which question is shown, and what is on
/// disk. Times are built from the latest time the clock showed them, so a fixed
/// scenario stays in the past whenever the suite runs.
final class ScenarioMatrixChecks: XCTestCase {
    private var folder: URL!
    private var calendar: Calendar { .current }

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PickupMatrix-\(UUID().uuidString)", isDirectory: true)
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

    /// The latest time the clock showed this hour and minute, at least three
    /// hours ago so that a rest starting then is over. It is never much more
    /// than a day old, which is what the offer lives for, so a fixed scenario
    /// holds at any run time.
    private func recent(_ hour: Int, _ minute: Int = 0) -> Date {
        let now = Date().addingTimeInterval(-3 * 3600)
        guard let today = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) else {
            return now
        }
        return today <= now ? today : today.addingTimeInterval(-24 * 3600)
    }

    /// Nine hours of night ending at 07:00 on the day of `date`.
    private func nightRest(on date: Date) -> MotionRest {
        let wake = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: date) ?? date
        return MotionRest(start: wake.addingTimeInterval(-9 * 3600), end: wake, closed: true)
    }

    private func rest(start: Date, minutes: Int) -> MotionRest {
        MotionRest(start: start, end: start.addingTimeInterval(TimeInterval(minutes * 60)), closed: true)
    }

    private final class FakeMotion: MotionSource {
        var available = true
        var state: MotionState = .granted
        var history: [MotionRest] = []

        func request() async -> Bool { true }

        func rests(from start: Date, to end: Date, usualBed: Date?) async throws -> [MotionRest] { history }
    }

    @MainActor
    private func open(_ motion: FakeMotion) -> Store {
        let store = Store(folder: folder, schedule: { _ in }, motion: motion, notifier: QuietNotifier())
        store.load()
        store.setHaptics(false)
        return store
    }

    /// What is actually on disk, so a check does not trust the store's copy.
    private func storedNights() -> [SleepSession] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("nights.json")) else {
            return []
        }
        return (try? JSONDecoder().decode([SleepSession].self, from: data)) ?? []
    }

    private func storedTracking() -> Tracking? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("tracking.json")) else {
            return nil
        }
        return try? JSONDecoder().decode(Tracking.self, from: data)
    }

    // MARK: - Day one

    /// Nothing on the phone, one night and one still afternoon: the night is
    /// written, the nap is a question, and both survive a relaunch.
    @MainActor
    func testANewUserOnDayOneStoresTheNightAndAsksAboutTheNap() async {
        let nap = recent(13)
        let motion = FakeMotion()
        motion.history = [nightRest(on: nap), rest(start: nap, minutes: 60)]
        let store = open(motion)

        await store.refresh()

        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.sessions.first?.kind, .night)
        XCTAssertEqual(Stats.napSessions(store.sessions).count, 0)
        XCTAssertEqual(store.napOffer?.bedtime, nap)
        XCTAssertEqual(store.napOffer?.window ?? 0, 3600, accuracy: 1)
        XCTAssertEqual(store.sleepDay(nap)?.naps.count ?? 0, 0, "the unanswered nap must not count")

        XCTAssertEqual(storedNights().count, 1)
        XCTAssertEqual(storedTracking()?.napOffer?.bedtime, nap)
        XCTAssertEqual(storedTracking()?.napOffer?.settled, false)

        let relaunched = open(motion)
        XCTAssertEqual(relaunched.sessions.first?.id, store.sessions.first?.id)
        XCTAssertEqual(relaunched.napOffer?.bedtime, nap)
        XCTAssertEqual(Stats.napSessions(relaunched.sessions).count, 0)
    }

    // MARK: - Months of history

    /// Sixty saved days survive a new import with their identity and windows
    /// intact. A re-detected night is folded into the row already there, not
    /// written a second time.
    @MainActor
    func testALongTimeUserKeepsEveryPastDayThroughNewImports() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var saved: [SleepSession] = []
        for offset in 1...60 {
            saved.append(
                SleepSession(
                    bedtime: at(-offset - 1, 23),
                    wake: at(-offset, 7),
                    source: .manual,
                    note: "day \(offset)"
                )
            )
        }
        try JSONEncoder().encode(saved).write(to: folder.appendingPathComponent("nights.json"))
        let ids = saved.map(\.id)

        let nap = recent(13)
        let motion = FakeMotion()
        motion.history = [
            rest(start: saved[0].bedtime, minutes: 8 * 60),
            rest(start: nap, minutes: 60)
        ]
        let store = open(motion)

        await store.refresh()

        XCTAssertEqual(store.sessions.count, 60)
        XCTAssertEqual(Set(store.sessions.map(\.id)), Set(ids))
        XCTAssertEqual(store.session(ids[0])?.bedtime, saved[0].bedtime)
        XCTAssertEqual(store.session(ids[59])?.wake, saved[59].wake)
        XCTAssertEqual(storedNights().count, 60)
        XCTAssertEqual(storedNights().map(\.id), ids)
        XCTAssertEqual(store.napOffer?.bedtime, nap)
        XCTAssertEqual(storedTracking()?.napOffer?.bedtime, nap)
    }

    // MARK: - Night shift

    /// The morning sleep a shift worker types in survives an import, motion
    /// does not invent a second night for it, and a doze that begins before
    /// midnight is kept as a nap on the day it ended.
    @MainActor
    func testANightShiftUserKeepsTheMorningSleepAndGetsTheLateDoze() async {
        let shiftWake = recent(16)
        let shiftBed = shiftWake.addingTimeInterval(-8 * 3600)
        let motion = FakeMotion()
        let store = open(motion)
        XCTAssertEqual(store.save(NightDraft(bedtime: shiftBed, wake: shiftWake)), .saved)
        guard let typed = store.sessions.first else { return XCTFail("the morning sleep was not saved") }
        XCTAssertEqual(typed.kind, .night)

        let dozeWake = recent(0, 40)
        let dozeBed = dozeWake.addingTimeInterval(-50 * 60)
        motion.history = [
            MotionRest(start: shiftBed, end: shiftWake, closed: true),
            MotionRest(start: dozeBed, end: dozeWake, closed: true)
        ]

        await store.refresh()

        XCTAssertEqual(store.sessions.count, 1, "a daytime sleep is not inferred as a night")
        XCTAssertEqual(store.sessions.first?.id, typed.id)
        XCTAssertEqual(store.napOffer?.bedtime, dozeBed)
        XCTAssertEqual(store.napOffer?.window ?? 0, 50 * 60, accuracy: 1)

        guard let outcome = store.acceptNapOffer() else { return XCTFail("no doze to accept") }
        XCTAssertEqual(outcome, .saved)
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(Stats.napSessions(store.sessions).count, 1)
        XCTAssertEqual(store.sleepDay(dozeWake)?.naps.count, 1)
        XCTAssertEqual(store.session(typed.id)?.bedtime, typed.bedtime, "the typed night was renumbered")
        XCTAssertEqual(storedNights().count, 2)
    }

    // MARK: - Motion switched off

    /// A person who never turns on motion gets no automatic sleep at all, even
    /// when they toggle nap offers; typed naps are theirs to keep.
    @MainActor
    func testAUserWhoNeverEnablesMotionKeepsOnlyTypedNaps() async throws {
        var prefs = Preferences()
        prefs.motionRead = false
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(prefs).write(to: folder.appendingPathComponent("prefs.json"))

        let nap = recent(13)
        let motion = FakeMotion()
        motion.history = [nightRest(on: nap), rest(start: nap, minutes: 60)]
        let store = open(motion)

        await store.refresh()
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(store.napOffer)
        XCTAssertNil(storedTracking()?.napOffer)

        XCTAssertEqual(
            store.save(NightDraft(bedtime: nap, wake: nap.addingTimeInterval(3600), kind: .nap)),
            .saved
        )
        XCTAssertEqual(Stats.napSessions(store.sessions).count, 1)

        await store.setNapDetection(false)
        await store.setNapDetection(true)
        await store.refresh()

        XCTAssertEqual(store.sessions.count, 1, "motion is off, so nothing else may be recorded")
        XCTAssertNil(store.napOffer)
        XCTAssertEqual(storedNights().count, 1)
    }

    // MARK: - Health nap beside an inferred night

    /// A nap imported from Health and a night inferred from motion share a day
    /// without being merged, and the Health nap answers the offer for its own
    /// window. Health import is not in the free-signed build, so the imported
    /// row is put in place the way the Health importer does it.
    @MainActor
    func testAHealthNapAndAnInferredNightShareADay() async {
        let nap = recent(13)
        let healthNap = SleepSession(
            bedtime: nap,
            wake: nap.addingTimeInterval(3600),
            source: .health
        )
        let motion = FakeMotion()
        let store = open(motion)
        store.restore(healthNap)

        motion.history = [nightRest(on: nap), rest(start: nap, minutes: 60)]
        await store.refresh()

        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(store.session(healthNap.id)?.source, .health)
        XCTAssertEqual(store.sleepDay(nap)?.sessions.count, 2)
        XCTAssertEqual(store.sleepDay(nap)?.naps.count, 1)
        XCTAssertEqual(store.sleepDay(nap)?.asleep ?? 0, 10 * 3600, accuracy: 1)
        XCTAssertNil(store.napOffer, "the imported nap already covers that window")
        XCTAssertNil(storedTracking()?.napOffer)

        let relaunched = open(motion)
        XCTAssertEqual(relaunched.sessions.count, 2)
        XCTAssertEqual(relaunched.session(healthNap.id)?.bedtime, healthNap.bedtime)
    }

    // MARK: - The switch, mid-history

    /// Off removes the question, on asks again for the day's newest rest. No
    /// nap is ever written by either.
    @MainActor
    func testTurningNapOffersOffThenOnAsksAgain() async {
        let nap = recent(13)
        let motion = FakeMotion()
        motion.history = [rest(start: nap, minutes: 60)]
        let store = open(motion)
        await store.refresh()
        XCTAssertEqual(store.napOffer?.bedtime, nap)

        await store.setNapDetection(false)
        XCTAssertNil(store.napOffer)
        XCTAssertNil(storedTracking()?.napOffer)

        await store.setNapDetection(true)
        XCTAssertEqual(store.napOffer?.bedtime, nap)
        XCTAssertEqual(storedTracking()?.napOffer?.bedtime, nap)
        XCTAssertTrue(store.sessions.isEmpty)
    }

    // MARK: - Sparse and duplicated samples

    /// The same window twice, a stale rest from days ago, and an unordered
    /// list: one night, one question, no duplicated row, no old question.
    @MainActor
    func testSparseAndDuplicatedMotionSamplesDoNotDuplicateOrMisdate() async {
        let nap = recent(13)
        let night = nightRest(on: nap)
        let napRest = rest(start: nap, minutes: 60)
        let stale = rest(start: at(-3, 13), minutes: 60)

        let motion = FakeMotion()
        motion.history = [napRest, night, napRest, stale, night]
        let store = open(motion)

        await store.refresh()

        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.sessions.first?.kind, .night)
        XCTAssertEqual(store.napOffer?.bedtime, nap)
        XCTAssertEqual(store.napOffer?.window ?? 0, 3600, accuracy: 1)
        XCTAssertEqual(storedTracking()?.napOffer?.bedtime, nap)

        let relaunched = open(motion)
        await relaunched.refresh()
        XCTAssertEqual(relaunched.sessions.count, 1, "a re-import duplicated the night")
        XCTAssertEqual(relaunched.napOffer?.bedtime, nap)
    }

    // MARK: - Rule boundaries

    /// Exactly 45 minutes is a nap, and it is the smallest rest offered.
    @MainActor
    func testAStillStretchOfExactlyFortyFiveMinutesIsOffered() async {
        let nap = recent(13)
        let motion = FakeMotion()
        motion.history = [rest(start: nap, minutes: 45)]
        let store = open(motion)

        await store.refresh()

        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.napOffer?.bedtime, nap)
        XCTAssertEqual(store.napOffer?.window ?? 0, 45 * 60, accuracy: 1)
        XCTAssertEqual(store.napOffer?.kind, .nap)
    }

    /// A doze that starts at 23:50 and ends at 00:40 is a nap filed under the
    /// day it ended, not a night and not nothing.
    @MainActor
    func testAStretchStartingJustBeforeMidnightIsANapOnItsWakeDay() async {
        let wake = recent(0, 40)
        let bed = wake.addingTimeInterval(-50 * 60)
        XCTAssertLessThan(bed, calendar.startOfDay(for: wake), "the rest must cross midnight")

        let motion = FakeMotion()
        motion.history = [MotionRest(start: bed, end: wake, closed: true)]
        let store = open(motion)
        await store.refresh()

        XCTAssertEqual(store.napOffer?.bedtime, bed)
        XCTAssertEqual(store.napOffer?.kind, .nap)
        guard let outcome = store.acceptNapOffer() else { return XCTFail("no doze to accept") }
        XCTAssertEqual(outcome, .saved)
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.sessions.first?.kind, .nap)
        XCTAssertEqual(store.sessions.first?.day, calendar.startOfDay(for: wake))
    }

    /// Two long stretches on one day ask one question. Accepting the first
    /// leaves the second unrecorded and unasked, because the day is answered.
    @MainActor
    func testTwoLongStretchesOnOneDayAskOnce() async {
        let second = recent(14)
        let first = second.addingTimeInterval(-4 * 3600)
        let motion = FakeMotion()
        motion.history = [
            rest(start: first, minutes: 90),
            rest(start: second, minutes: 90)
        ]
        let store = open(motion)
        await store.refresh()

        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.napOffer?.bedtime, first, "the earliest of the longest rests")

        guard let outcome = store.acceptNapOffer() else { return XCTFail("no nap to accept") }
        XCTAssertEqual(outcome, .saved)
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(Stats.napSessions(store.sessions).count, 1)
        XCTAssertNil(store.napOffer)

        let relaunched = open(motion)
        await relaunched.refresh()
        XCTAssertEqual(relaunched.sessions.count, 1, "the second stretch was added as a second nap")
        XCTAssertNil(relaunched.napOffer)
    }

    // MARK: - Days away

    /// Five days without opening the app must not invent a five-day night. The
    /// night motion still remembers is kept, the newest nap is asked about, and
    /// the old night does not ask to be reviewed.
    @MainActor
    func testSeveralDaysWithoutOpeningInventNoNights() async throws {
        let fiveDaysAgo = Date().addingTimeInterval(-5 * 24 * 3600)
        let lastOpen = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: fiveDaysAgo) ?? fiveDaysAgo
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(Tracking(lastActive: lastOpen))
            .write(to: folder.appendingPathComponent("tracking.json"))

        let oldNight = MotionRest(start: at(-5, 23), end: at(-4, 7), closed: true)
        let nap = recent(13)
        let motion = FakeMotion()
        motion.history = [oldNight, rest(start: nap, minutes: 60)]
        let store = open(motion)

        await store.refresh()

        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.sessions.first?.kind, .night)
        XCTAssertEqual(store.sessions.first?.window ?? 0, 8 * 3600, accuracy: 1)
        XCTAssertNil(store.pendingReview, "a night from days ago must not ask to be reviewed")
        XCTAssertEqual(store.napOffer?.bedtime, nap)
        XCTAssertEqual(storedNights().count, 1)
    }

    // MARK: - Files from before the offer

    /// A log and tracking file written before this change still load, keep
    /// their defaults, and take a new offer beside them.
    @MainActor
    func testOldFilesStillDecodeAndAcceptANewOffer() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let modern = SleepSession(bedtime: at(-2, 23), wake: at(-1, 7), source: .pickup)
        var sessionObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(modern)) as? [String: Any]
        )
        sessionObject.removeValue(forKey: "note")
        sessionObject.removeValue(forKey: "kind")
        sessionObject.removeValue(forKey: "reviewed")
        try JSONSerialization.data(withJSONObject: [sessionObject])
            .write(to: folder.appendingPathComponent("nights.json"))

        var trackingObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(Tracking(lastActive: at(-1, 12))))
                as? [String: Any]
        )
        trackingObject.removeValue(forKey: "napOffer")
        try JSONSerialization.data(withJSONObject: trackingObject)
            .write(to: folder.appendingPathComponent("tracking.json"))

        let nap = recent(13)
        let motion = FakeMotion()
        motion.history = [rest(start: nap, minutes: 60)]
        let store = open(motion)

        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.sessions.first?.kind, .night)
        XCTAssertEqual(store.sessions.first?.note, "")
        XCTAssertNil(store.tracking.napOffer)

        await store.refresh()

        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.napOffer?.bedtime, nap)
        XCTAssertEqual(storedNights().count, 1)
    }
}
