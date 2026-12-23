import Foundation
import XCTest

/// A still phone is not a nap. Motion records nights; a daytime rest is offered
/// once, and nothing is stored, counted or written to Health until someone
/// answers. These checks play whole days of motion and then ask the store what
/// it did with them.
final class NapOfferChecks: XCTestCase {
    private var folder: URL!
    private var calendar: Calendar { .current }

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PickupNaps-\(UUID().uuidString)", isDirectory: true)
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

    /// The latest day whose 16:00 has passed, so a fixed afternoon is always in
    /// the past and never more than a day old. The offer only lives for a day.
    private func settledDay() -> Int {
        guard let four = calendar.date(bySettingHour: 16, minute: 0, second: 0, of: Date()) else {
            return -1
        }
        return four <= Date() ? 0 : -1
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

    /// 55 minutes still, 5 minutes walking, repeated from 09:00 to 13:00. This
    /// is the morning that used to become four naps in the log.
    private func deskRests(_ day: Int) -> [MotionRest] {
        let samples = [
            MotionSample(start: at(day, 9), kind: .still),
            MotionSample(start: at(day, 9, 55), kind: .active),
            MotionSample(start: at(day, 10), kind: .still),
            MotionSample(start: at(day, 10, 55), kind: .active),
            MotionSample(start: at(day, 11), kind: .still),
            MotionSample(start: at(day, 11, 55), kind: .active),
            MotionSample(start: at(day, 12), kind: .still),
            MotionSample(start: at(day, 12, 55), kind: .active),
            MotionSample(start: at(day, 13), kind: .still),
            MotionSample(start: at(day, 17), kind: .active)
        ]
        return RestRuns.detect(samples, until: at(day, 17, 30))
    }

    /// The whole point: a day of short checks asks one question and writes
    /// nothing. The question survives a relaunch; it is stored beside the
    /// sessions, not among them.
    @MainActor
    func testADeskDayStoresNoNapsAndAsksOnce() async {
        let day = settledDay()
        let motion = FakeMotion()
        motion.history = deskRests(day)
        let store = open(motion)

        await store.refresh()

        XCTAssertTrue(store.sessions.isEmpty, "a still phone must not fill the log")
        XCTAssertEqual(store.napOffer?.kind, .nap)
        XCTAssertEqual(store.napOffer?.window ?? 0, 55 * 60, accuracy: 1)
        XCTAssertNil(store.sleepDay(at(day, 0)), "an unanswered nap is not counted")

        let relaunched = open(motion)
        XCTAssertEqual(relaunched.napOffer?.bedtime, store.napOffer?.bedtime)
        XCTAssertTrue(relaunched.sessions.isEmpty)
    }

    /// One tap stores the offered window and every total sees it.
    @MainActor
    func testAcceptingTheOfferStoresOneNapAndCountsIt() async {
        let day = settledDay()
        let motion = FakeMotion()
        motion.history = deskRests(day)
        let store = open(motion)
        await store.refresh()
        guard let offer = store.napOffer else { return XCTFail("no nap offered") }

        guard let outcome = store.acceptNapOffer() else { return XCTFail("no offer to accept") }
        XCTAssertEqual(outcome, .saved)
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.sessions.first?.kind, .nap)
        XCTAssertEqual(store.sessions.first?.bedtime, offer.bedtime)
        XCTAssertEqual(store.sessions.first?.source, .pickup)
        XCTAssertEqual(store.sleepDay(offer.day)?.asleep ?? 0, offer.asleep, accuracy: 1)
        XCTAssertNil(store.napOffer, "an answered offer is not asked again")

        let relaunched = open(motion)
        XCTAssertEqual(relaunched.sessions.count, 1)
        XCTAssertNil(relaunched.napOffer)
    }

    /// A no is remembered: the day is settled, the log stays empty, and the
    /// next launch does not offer a second still stretch of the same day.
    @MainActor
    func testRefusingTheOfferLeavesTheLogEmptyAndStopsAsking() async {
        let day = settledDay()
        let motion = FakeMotion()
        motion.history = deskRests(day)
        let store = open(motion)
        await store.refresh()
        XCTAssertNotNil(store.napOffer)

        store.dismissNapOffer()

        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(store.napOffer)

        let relaunched = open(motion)
        await relaunched.refresh()
        XCTAssertTrue(relaunched.sessions.isEmpty)
        XCTAssertNil(relaunched.napOffer, "a refused day must not ask again")
    }

    /// When there is a real nap, it is the longest rest that is offered, and
    /// the shorter stillness of the same day is never a second question.
    @MainActor
    func testTheLongestRestIsTheOneOffered() async {
        let day = settledDay()
        let motion = FakeMotion()
        motion.history = [
            MotionRest(start: at(day, 12, 30), end: at(day, 14), closed: true),
            MotionRest(start: at(day, 14, 10), end: at(day, 15), closed: true)
        ]
        let store = open(motion)

        await store.refresh()

        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.napOffer?.window ?? 0, 90 * 60, accuracy: 1)
        XCTAssertEqual(store.napOffer?.bedtime, at(day, 12, 30))
    }

    /// Nights are unaffected: still inferred, still saved, while the day's nap
    /// waits for an answer.
    @MainActor
    func testANightIsStillRecordedAndOnlyTheNapIsAsked() async {
        let day = settledDay()
        let motion = FakeMotion()
        motion.history = [
            MotionRest(start: at(day - 1, 22), end: at(day, 7), closed: true),
            MotionRest(start: at(day, 12, 30), end: at(day, 14), closed: true)
        ]
        let store = open(motion)

        await store.refresh()

        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.sessions.first?.kind, .night)
        XCTAssertEqual(store.sessions.first?.source, .pickup)
        XCTAssertEqual(store.napOffer?.window ?? 0, 90 * 60, accuracy: 1)
    }

    /// Motion keeps seven days, but an old rest is not worth a question.
    @MainActor
    func testAThreeDayOldRestIsNotOffered() async {
        let motion = FakeMotion()
        motion.history = [MotionRest(start: at(-3, 13), end: at(-3, 14), closed: true)]
        let store = open(motion)

        await store.refresh()

        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(store.napOffer, "an old nap is not worth a question")
    }

    /// A longer nap yesterday must not hide a short one today: the newest day
    /// is the one asked about.
    @MainActor
    func testANewDayIsAskedAboutEvenAfterALongerOlderNap() async throws {
        let day = settledDay()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let settled = Tracking(
            napOffer: NapOffer(
                bedtime: at(day - 1, 12),
                wake: at(day - 1, 14, 30),
                settled: true
            )
        )
        try JSONEncoder().encode(settled).write(to: folder.appendingPathComponent("tracking.json"))

        let motion = FakeMotion()
        motion.history = [MotionRest(start: at(day, 13), end: at(day, 13, 55), closed: true)]
        let store = open(motion)

        await store.refresh()

        XCTAssertEqual(store.napOffer?.bedtime, at(day, 13))
        XCTAssertEqual(store.napOffer?.window ?? 0, 55 * 60, accuracy: 1)
    }

    /// A nap typed in for the same window answers the question, so the card
    /// disappears instead of asking about a rest already on the log.
    @MainActor
    func testAddingTheNapYourselfEndsTheQuestion() async {
        let day = settledDay()
        let motion = FakeMotion()
        motion.history = deskRests(day)
        let store = open(motion)
        await store.refresh()
        guard let offer = store.napOffer else { return XCTFail("no nap offered") }

        let manual = NightDraft(bedtime: offer.bedtime, wake: offer.wake, kind: .nap)
        XCTAssertEqual(store.save(manual), .saved)
        XCTAssertNil(store.napOffer)
    }

    /// A tracking file from before the offer existed still loads, with no
    /// question waiting in it.
    func testTrackingFromBeforeTheOfferStillLoads() throws {
        let encoded = try JSONEncoder().encode(Tracking())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "napOffer")
        let decoded = try JSONDecoder().decode(
            Tracking.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertNil(decoded.napOffer)
    }

    /// The switch means what it says: off takes the question away, and a nap
    /// typed in by hand is still kept.
    @MainActor
    func testTurningOffNapOffersRemovesTheQuestion() async {
        let day = settledDay()
        let motion = FakeMotion()
        motion.history = deskRests(day)
        let store = open(motion)
        await store.refresh()
        XCTAssertNotNil(store.napOffer)

        await store.setNapDetection(false)
        XCTAssertNil(store.napOffer)

        let manual = NightDraft(bedtime: at(day, 13), wake: at(day, 14), kind: .nap)
        XCTAssertEqual(store.save(manual), .saved)
        XCTAssertEqual(store.sessions.first?.kind, .nap)
    }

    /// The switch wins even over a question already on disk, which is what a
    /// launch between writing the preference and clearing the offer leaves.
    @MainActor
    func testAnOffSwitchHidesAndClearsAStoredOffer() async throws {
        let day = settledDay()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(Preferences(napDetection: false))
            .write(to: folder.appendingPathComponent("prefs.json"))
        try JSONEncoder().encode(
            Tracking(napOffer: NapOffer(bedtime: at(day, 13), wake: at(day, 14), settled: false))
        ).write(to: folder.appendingPathComponent("tracking.json"))

        let motion = FakeMotion()
        motion.history = deskRests(day)
        let store = open(motion)
        await store.refresh()

        XCTAssertNil(store.napOffer)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(store.tracking.napOffer, "the stale question was not cleared")
    }
}
