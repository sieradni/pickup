import Foundation
import XCTest

/// Nobody opens a sleep app the second they wake up. Each check is a real
/// night followed by a different way of not opening the app: at lunch, in the
/// evening, days later, in the middle of the night, or never, with only the
/// background probe running. The motion history is played as samples, the way
/// the phone reports it, against the real store at a chosen time.
final class LateOpenChecks: XCTestCase {
    private var folder: URL!
    private var calendar: Calendar { .current }

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PickupLate-\(UUID().uuidString)", isDirectory: true)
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

    /// A phone that remembers a week of samples up to the moment it is asked.
    private final class Phone: MotionSource {
        var available = true
        var state: MotionState = .granted
        var samples: [MotionSample] = []
        private(set) var asked = 0

        func request() async -> Bool {
            asked += 1
            state = .granted
            return true
        }

        func rests(from start: Date, to end: Date, usualBed: Date?) async throws -> [MotionRest] {
            // Reading history takes a moment, during which the app keeps going.
            await Task.yield()
            let known = samples.filter { $0.start >= start && $0.start < end }
            return RestRuns.detect(known, until: end, since: start, usualBed: usualBed)
        }
    }

    private final class Messages: SleepNotifier {
        var granted = true
        var sent: [MorningSummary] = []
        func request() async -> Bool { granted }
        func allowed() async -> Bool { granted }
        func send(_ summary: MorningSummary) async { sent.append(summary) }
        func clear() {}
    }

    /// Something always happened before the first night of a scenario, so the
    /// history does not begin inside a sleep.
    private func day(_ offset: Int) -> [MotionSample] {
        [
            MotionSample(start: at(offset, 12), kind: .active),
            MotionSample(start: at(offset, 12, 30), kind: .handled),
            MotionSample(start: at(offset, 13), kind: .active),
            MotionSample(start: at(offset, 13, 20), kind: .handled)
        ]
    }

    private func plainNight(_ wakeDay: Int, bed: (Int, Int) = (23, 0), wake: (Int, Int) = (7, 0)) -> [MotionSample] {
        day(wakeDay - 1) + [
            MotionSample(start: at(wakeDay - 1, bed.0, bed.1), kind: .still),
            MotionSample(start: at(wakeDay, wake.0, wake.1), kind: .active),
            MotionSample(start: at(wakeDay, wake.0 + 1, wake.1), kind: .handled)
        ]
    }

    @MainActor
    private func open(
        _ phone: Phone,
        at time: Date,
        messages: Messages = Messages()
    ) -> Store {
        let store = Store(
            folder: folder,
            schedule: { _ in },
            motion: phone,
            notifier: messages,
            clock: { time }
        )
        store.load()
        store.setHaptics(false)
        return store
    }

    private func write(_ tracking: Tracking) throws {
        try JSONEncoder().encode(tracking).write(to: folder.appendingPathComponent("tracking.json"))
    }

    private func write(_ sessions: [SleepSession]) throws {
        try JSONEncoder().encode(sessions).write(to: folder.appendingPathComponent("nights.json"))
    }

    private func expect(
        _ session: SleepSession?,
        _ bed: Date,
        _ wake: Date,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(session?.bedtime, bed, "bedtime", file: file, line: line)
        XCTAssertEqual(session?.wake, wake, "wake", file: file, line: line)
    }

    // MARK: - Opened late

    /// The complaint itself: up at 07:00, app opened at noon, at 14:00, at 17:00
    /// or just before the next night. It is the same night every time.
    @MainActor
    func testTheNightIsTheSameHoweverLateTheAppIsOpened() async throws {
        for hour in [7, 9, 12, 14, 17, 22] {
            try write(Tracking(lastActive: at(-1, 22, 50)))
            try write([SleepSession]())
            let phone = Phone()
            phone.samples = plainNight(0)
            let store = open(phone, at: at(0, hour, 30))

            await store.refresh()

            XCTAssertEqual(store.sessions.count, 1, "opened at \(hour):30")
            expect(store.sessions.first, at(-1, 23), at(0, 7))
        }
    }

    /// Sleep was pressed and nothing after it. The press keeps its time, and
    /// the wake is when the phone was picked up, not when the app was opened.
    @MainActor
    func testAForgottenWakePressEndsWhenThePhoneWasPickedUp() async throws {
        for hour in [8, 14, 20] {
            try write(Tracking(bedtime: at(-1, 22, 45)))
            try write([SleepSession]())
            let phone = Phone()
            phone.samples = plainNight(0)
            let store = open(phone, at: at(0, hour))

            await store.refresh()

            XCTAssertFalse(store.sleeping, "opened at \(hour)")
            XCTAssertEqual(store.sessions.count, 1, "opened at \(hour)")
            expect(store.sessions.first, at(-1, 22, 45), at(0, 7))
        }
    }

    /// A nap started with the button and forgotten ends when it ended, instead
    /// of running on into the evening.
    @MainActor
    func testAForgottenNapPressEndsWhenTheNapDid() async throws {
        try write(Tracking(bedtime: at(0, 14)))
        let phone = Phone()
        phone.samples = day(-1) + [
            MotionSample(start: at(0, 14, 3), kind: .still),
            MotionSample(start: at(0, 15, 10), kind: .active),
            MotionSample(start: at(0, 15, 30), kind: .still),
            MotionSample(start: at(0, 18), kind: .active)
        ]
        let store = open(phone, at: at(0, 18, 30))

        await store.refresh()

        XCTAssertFalse(store.sleeping)
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.sessions.first?.kind, .nap)
        expect(store.sessions.first, at(0, 14), at(0, 15, 10))
    }

    /// Two calls arrive together at launch. Neither may decide the night before
    /// the history has been read.
    @MainActor
    func testTwoRefreshesAtOnceRecordOneRightNight() async throws {
        try write(Tracking(lastActive: at(-1, 22, 50)))
        let phone = Phone()
        phone.samples = plainNight(0)
        let store = open(phone, at: at(0, 14))

        async let first: Void = store.refresh()
        async let second: Void = store.refresh()
        _ = await (first, second)

        XCTAssertEqual(store.sessions.count, 1)
        expect(store.sessions.first, at(-1, 23), at(0, 7))
    }

    /// Four days away. Every night is there, each with its own times, and they
    /// can all be accepted in one go.
    @MainActor
    func testDaysAwayAreFilledInAndAcceptedTogether() async {
        let phone = Phone()
        phone.samples = (-3...0).flatMap { plainNight($0, wake: (7, 10 + $0)) }
        let store = open(phone, at: at(0, 19))

        await store.refresh()

        XCTAssertEqual(store.sessions.count, 4)
        XCTAssertEqual(store.sessions.map(\.wake), (-3...0).reversed().map { at($0, 7, 10 + $0) })
        XCTAssertEqual(store.pendingReview?.wake, at(0, 7, 10))
        XCTAssertEqual(store.addedWhileAway.count, 3)

        store.markAllReviewed()
        XCTAssertNil(store.pendingReview)
        XCTAssertTrue(store.addedWhileAway.isEmpty)
    }

    /// The history reaches back into the middle of a night from a week ago. Half
    /// a night is not recorded as a short one.
    @MainActor
    func testANightTheHistoryOnlyHasTheEndOfIsLeftOut() async {
        let phone = Phone()
        phone.samples = [
            MotionSample(start: at(-7, 3), kind: .still),
            MotionSample(start: at(-7, 7), kind: .active)
        ] + plainNight(0)
        let store = open(phone, at: at(0, 2, 30).addingTimeInterval(6 * 3600))

        await store.refresh()
        XCTAssertEqual(store.sessions.map(\.wake), [at(0, 7)])
    }

    // MARK: - On the phone in bed

    /// Scrolling until 23:40, scrolling again from 06:50. The phone never walked
    /// anywhere, and none of it was sleep.
    @MainActor
    func testScrollingInBedIsNotSleep() async {
        let phone = Phone()
        phone.samples = day(-1) + [
            MotionSample(start: at(-1, 22), kind: .active),
            MotionSample(start: at(-1, 22, 10), kind: .handled),
            MotionSample(start: at(-1, 22, 40), kind: .still),
            MotionSample(start: at(-1, 22, 44), kind: .handled),
            MotionSample(start: at(-1, 23, 40), kind: .still),
            MotionSample(start: at(0, 6, 50), kind: .handled),
            MotionSample(start: at(0, 7, 15), kind: .still),
            MotionSample(start: at(0, 7, 18), kind: .handled),
            MotionSample(start: at(0, 7, 40), kind: .active)
        ]
        let store = open(phone, at: at(0, 12))

        await store.refresh()

        XCTAssertEqual(store.sessions.count, 1)
        expect(store.sessions.first, at(-1, 23, 40), at(0, 6, 50))
        XCTAssertEqual(store.sessions.first?.awake ?? -1, 0, accuracy: 1)
    }

    /// Awake with the phone from 02:00 to 03:00 is one night with an hour out of
    /// it, and rolling over is nothing at all.
    @MainActor
    func testAnHourAwakeOnThePhoneIsAwakeTimeInsideTheNight() async {
        let phone = Phone()
        phone.samples = day(-1) + [
            MotionSample(start: at(-1, 23), kind: .still),
            MotionSample(start: at(0, 0, 30), kind: .handled),
            MotionSample(start: at(0, 0, 31), kind: .still),
            MotionSample(start: at(0, 2), kind: .handled),
            MotionSample(start: at(0, 3), kind: .still),
            MotionSample(start: at(0, 7), kind: .active)
        ]
        let store = open(phone, at: at(0, 12))

        await store.refresh()

        XCTAssertEqual(store.sessions.count, 1)
        expect(store.sessions.first, at(-1, 23), at(0, 7))
        XCTAssertEqual(store.sessions.first?.awake ?? 0, 3600, accuracy: 1)
    }

    /// The alarm at 07:00 is put off and sleep goes on until 09:30.
    @MainActor
    func testALieInAfterTheAlarmIsStillTheNight() async {
        let phone = Phone()
        phone.samples = day(-1) + [
            MotionSample(start: at(-1, 23), kind: .still),
            MotionSample(start: at(0, 7), kind: .handled),
            MotionSample(start: at(0, 7, 8), kind: .still),
            MotionSample(start: at(0, 9, 30), kind: .active)
        ]
        let store = open(phone, at: at(0, 12))

        await store.refresh()
        expect(store.sessions.first, at(-1, 23), at(0, 9, 30))
    }

    /// An evening on the sofa with the phone on the table is not the start of
    /// the night, with or without a usual bedtime to compare it with.
    @MainActor
    func testAnEveningOnTheSofaIsNotTheNight() async throws {
        for known in [false, true] {
            let history = known
                ? (2...6).map { SleepSession(bedtime: at(-$0, 23), wake: at(1 - $0, 7), source: .manual, reviewed: true) }
                : []
            try write(history)
            let phone = Phone()
            phone.samples = day(-1) + [
                MotionSample(start: at(-1, 19, 30), kind: .still),
                MotionSample(start: at(-1, 21), kind: .active),
                MotionSample(start: at(-1, 21, 5), kind: .handled),
                MotionSample(start: at(-1, 21, 40), kind: .still),
                MotionSample(start: at(-1, 22), kind: .active),
                MotionSample(start: at(-1, 22, 30), kind: .still),
                MotionSample(start: at(0, 7), kind: .active)
            ]
            let store = open(phone, at: at(0, 12))

            await store.refresh()
            expect(store.sessions.first, at(-1, 22, 30), at(0, 7))
        }
    }

    /// One doubtful reading that lasts all night is a sensor that is unsure, not
    /// somebody holding a phone for eight hours.
    func testAnUnsureSensorDoesNotLoseTheNight() {
        let samples = [
            MotionSample(start: at(-1, 23), kind: .still),
            MotionSample(start: at(0, 1), kind: .handled),
            MotionSample(start: at(0, 5), kind: .still),
            MotionSample(start: at(0, 7), kind: .active)
        ]
        let rests = RestRuns.detect(samples, until: at(0, 9))
        XCTAssertEqual(rests.map(\.start), [at(-1, 23)])
        XCTAssertEqual(rests.map(\.end), [at(0, 7)])
    }

    // MARK: - Opened during the night

    /// Opened at 03:00, then again at noon. The first look records nothing; the
    /// second has the whole night, with the look inside it.
    @MainActor
    func testALookAtThreeInTheMorningDoesNotCutTheNight() async throws {
        try write(Tracking(lastActive: at(-1, 22, 50)))
        let phone = Phone()
        phone.samples = day(-1) + [
            MotionSample(start: at(-1, 23), kind: .still),
            MotionSample(start: at(0, 2, 58), kind: .handled),
            MotionSample(start: at(0, 3, 10), kind: .still),
            MotionSample(start: at(0, 7), kind: .active)
        ]
        let night = open(phone, at: at(0, 3))
        await night.refresh()
        night.noteBackground()
        XCTAssertTrue(night.sessions.isEmpty, "the night was not over")

        let noon = open(phone, at: at(0, 12))
        await noon.refresh()
        XCTAssertEqual(noon.sessions.count, 1)
        expect(noon.sessions.first, at(-1, 23), at(0, 7))
        XCTAssertGreaterThan(noon.sessions.first?.awake ?? 0, 5 * 60)
        XCTAssertLessThan(noon.sessions.first?.awake ?? 0, 30 * 60)
    }

    /// Opened at 07:00 and accepted, then back to sleep until 09:00. The night
    /// grows, stays accepted, and keeps what was written about it.
    @MainActor
    func testGoingBackToSleepExtendsAnAcceptedNight() async {
        let phone = Phone()
        phone.samples = day(-1) + [
            MotionSample(start: at(-1, 23), kind: .still),
            MotionSample(start: at(0, 6, 59), kind: .handled),
            MotionSample(start: at(0, 7, 6), kind: .still),
            MotionSample(start: at(0, 9), kind: .active)
        ]
        let early = open(phone, at: at(0, 7, 5))
        await early.refresh()
        guard let first = early.sessions.first else { return XCTFail("nothing at 07:05") }
        var draft = NightDraft(night: first)
        draft.note = "windy"
        XCTAssertEqual(early.save(draft), .saved)

        let later = open(phone, at: at(0, 12))
        await later.refresh()

        XCTAssertEqual(later.sessions.count, 1)
        XCTAssertEqual(later.sessions.first?.id, first.id)
        XCTAssertEqual(later.sessions.first?.wake, at(0, 9))
        XCTAssertEqual(later.sessions.first?.note, "windy")
        XCTAssertNil(later.pendingReview, "an accepted night asked again")
    }

    // MARK: - Repairing what was recorded before

    /// The fifteen hour night an earlier version wrote is corrected by the
    /// history, in place; one that was accepted or typed in is left alone.
    @MainActor
    func testAnOverlongNightOnDiskIsCorrectedInPlace() async throws {
        let wrong = SleepSession(bedtime: at(-1, 22, 50), wake: at(0, 14), source: .pickup)
        try write([wrong])
        let phone = Phone()
        phone.samples = plainNight(0)
        let store = open(phone, at: at(0, 15))
        await store.refresh()

        XCTAssertEqual(store.sessions.map(\.id), [wrong.id])
        expect(store.sessions.first, at(-1, 23), at(0, 7))

        var typed = wrong
        typed.source = .manual
        typed.reviewed = true
        try write([typed])
        let kept = open(phone, at: at(0, 15))
        await kept.refresh()
        XCTAssertEqual(kept.sessions, [typed])
    }

    /// Two halves of a night on disk become the night, not a night beside them.
    @MainActor
    func testPiecesOfANightAreReplacedByTheWholeOfIt() async throws {
        try write([
            SleepSession(bedtime: at(-1, 23), wake: at(0, 2, 30), source: .pickup, note: "storm"),
            SleepSession(bedtime: at(0, 3), wake: at(0, 6, 50), source: .pickup)
        ])
        let phone = Phone()
        phone.samples = plainNight(0)
        let store = open(phone, at: at(0, 12))

        await store.refresh()

        XCTAssertEqual(store.sessions.count, 1)
        expect(store.sessions.first, at(-1, 23), at(0, 7))
        XCTAssertEqual(store.sessions.first?.note, "storm")
    }

    // MARK: - Without motion

    /// With no motion and a known pattern, a late opening estimates the usual
    /// wake and says it is an estimate. With no pattern it records nothing.
    @MainActor
    func testALateOpeningWithoutMotionIsAnEstimateOrNothing() async throws {
        let phone = Phone()
        phone.state = .denied
        try write(Tracking(lastActive: at(-1, 23)))
        let unknown = open(phone, at: at(0, 14))
        await unknown.refresh()
        XCTAssertTrue(unknown.sessions.isEmpty, "a fifteen hour night was invented")

        try write(Tracking(lastActive: at(-1, 23)))
        try write((2...6).map {
            SleepSession(bedtime: at(-$0, 23), wake: at(1 - $0, 7), source: .manual, reviewed: true)
        })
        let known = open(phone, at: at(0, 14))
        await known.refresh()
        XCTAssertEqual(known.sessions.count, 6)
        expect(known.sessions.first, at(-1, 23), at(0, 7))
        XCTAssertEqual(known.sessions.first?.basis, .estimate)
        XCTAssertEqual(known.pendingReview?.id, known.sessions.first?.id)
    }

    /// A bedtime after midnight still ends the same morning.
    func testAPressAfterMidnightEndsThatMorning() {
        let history = (1...4).map {
            SleepSession(bedtime: at(-$0, 0, 30), wake: at(-$0, 8), source: .manual)
        }
        XCTAssertEqual(
            SessionRecovery.resolve(
                bedtime: at(0, 0, 30),
                now: at(0, 20),
                sessions: history,
                goalHours: 8
            ),
            .closed(at(0, 8))
        )
    }

    /// Access refused once is not detection switched off for good: when it is
    /// granted in the phone's settings, the week is read at the next launch.
    @MainActor
    func testAccessGrantedLaterStartsDetection() async {
        let phone = Phone()
        phone.samples = plainNight(0)
        phone.state = .denied
        let refused = open(phone, at: at(0, 9))
        await refused.refresh()
        XCTAssertEqual(refused.detection, .denied)
        XCTAssertTrue(refused.sessions.isEmpty)

        phone.state = .granted
        let granted = open(phone, at: at(0, 12))
        await granted.refresh()
        XCTAssertEqual(granted.detection, .on)
        XCTAssertEqual(granted.sessions.count, 1)
    }

    /// Opening the app never raises the permission prompt; the button does, and
    /// the nights already on the phone appear at once.
    @MainActor
    func testAccessIsAskedForByTheButtonNotTheLaunch() async {
        let phone = Phone()
        phone.state = .unknown
        phone.samples = (-2...0).flatMap { plainNight($0) }
        let store = open(phone, at: at(0, 12))

        await store.refresh()
        XCTAssertEqual(phone.asked, 0)
        XCTAssertEqual(store.detection, .notAsked)

        await store.setMotionRead(true)
        XCTAssertEqual(phone.asked, 1)
        XCTAssertEqual(store.detection, .on)
        XCTAssertEqual(store.sessions.count, 3)
    }

    // MARK: - Never opened

    /// The app stays closed. The probe records the night once it is over,
    /// announces it once, and leaves the next opening nothing to do.
    @MainActor
    func testTheProbeRecordsTheNightAndSaysSoOnce() async {
        let phone = Phone()
        phone.samples = plainNight(0)
        let messages = Messages()
        let store = open(phone, at: at(0, 7), messages: messages)
        await store.setMorningSummary(true)

        let tooEarly = await store.probe(at(0, 4))
        XCTAssertFalse(tooEarly)
        let justUp = await store.probe(at(0, 7, 5))
        XCTAssertFalse(justUp, "five minutes of movement is not a morning yet")
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(messages.sent.isEmpty)

        let up = await store.probe(at(0, 7, 45))
        XCTAssertTrue(up)
        expect(store.sessions.first, at(-1, 23), at(0, 7))
        XCTAssertEqual(messages.sent.map(\.title), ["You slept 8h 00m"])

        let again = await store.probe(at(0, 9))
        XCTAssertTrue(again)
        XCTAssertEqual(messages.sent.count, 1)

        let opened = open(phone, at: at(0, 18), messages: messages)
        await opened.refresh()
        XCTAssertEqual(opened.sessions.count, 1)
        expect(opened.sessions.first, at(-1, 23), at(0, 7))
        XCTAssertEqual(opened.pendingReview?.id, opened.sessions.first?.id)
    }

    /// The summary is asked for, never assumed.
    @MainActor
    func testNothingIsAnnouncedUnlessItWasAskedFor() async {
        let phone = Phone()
        phone.samples = plainNight(0)
        let messages = Messages()
        let store = open(phone, at: at(0, 7), messages: messages)
        _ = await store.probe(at(0, 8))
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertTrue(messages.sent.isEmpty)

        messages.granted = false
        await store.setMorningSummary(true)
        XCTAssertFalse(store.prefs.morningSummary, "a switch stayed on for a refused permission")
    }

    /// A pressed bedtime is finished by the probe as well.
    @MainActor
    func testTheProbeEndsAPressedSleep() async throws {
        try write(Tracking(bedtime: at(-1, 22, 45)))
        let phone = Phone()
        phone.samples = plainNight(0)
        let store = open(phone, at: at(0, 7))

        _ = await store.probe(at(0, 3, 30))
        XCTAssertTrue(store.sleeping)
        _ = await store.probe(at(0, 8))
        XCTAssertFalse(store.sleeping)
        expect(store.sessions.first, at(-1, 22, 45), at(0, 7))
    }

    func testTheProbeKeepsTryingInTheMorningAndThenWaitsForTheNext() {
        let nights = (0..<5).map {
            SleepSession(bedtime: at(-$0 - 1, 22), wake: at(-$0, 7, 30), source: .pickup)
        }
        XCTAssertEqual(Probe.following(at(0, 7, 20), recorded: false, sessions: nights), at(0, 8, 5))
        XCTAssertEqual(Probe.following(at(0, 8, 5), recorded: true, sessions: nights), at(1, 7, 10))
        XCTAssertEqual(Probe.following(at(0, 17), recorded: false, sessions: nights), at(1, 7, 10))
    }

    // MARK: - Sleeping by day

    /// After a night shift the first day sleeps are asked about. Once there are
    /// three, the next one is recorded like any other night.
    @MainActor
    func testADaySleeperIsAskedAndThenKnown() async throws {
        let phone = Phone()
        phone.samples = [
            MotionSample(start: at(-1, 20), kind: .active),
            MotionSample(start: at(0, 8), kind: .still),
            MotionSample(start: at(0, 15), kind: .active)
        ]
        let new = open(phone, at: at(0, 18))
        await new.refresh()
        XCTAssertTrue(new.sessions.isEmpty)
        XCTAssertEqual(new.napOffer?.kind, .night)
        XCTAssertEqual(new.napOffer?.window ?? 0, 7 * 3600, accuracy: 1)
        XCTAssertEqual(new.acceptNapOffer(), .saved)

        try write(Tracking())
        try write((1...3).map {
            SleepSession(bedtime: at(-$0, 8, 30), wake: at(-$0, 15, 30), source: .manual, reviewed: true)
        })
        let known = open(phone, at: at(0, 18))
        await known.refresh()
        XCTAssertNil(known.napOffer)
        XCTAssertEqual(known.sessions.count, 4)
        expect(known.sessions.first, at(0, 8), at(0, 15))
    }

    /// Somebody who slept last night is not asked whether a phone left at their
    /// desk all day was sleep.
    @MainActor
    func testAWorkingDayAfterANightIsNotAskedAbout() async {
        let phone = Phone()
        phone.samples = plainNight(0) + [
            MotionSample(start: at(0, 9), kind: .still),
            MotionSample(start: at(0, 16), kind: .active)
        ]
        let store = open(phone, at: at(0, 18))
        await store.refresh()
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertNil(store.napOffer)
    }

    // MARK: - Health

    /// Times somebody corrected survive Health seeing the same night; a press of
    /// the button still learns its stages from it.
    func testHealthRefinesAPressButNotACorrection() {
        let health = SleepSession(
            bedtime: at(-1, 23, 10),
            wake: at(0, 6, 50),
            asleep: 7 * 3600,
            source: .health,
            stages: [Stage(kind: .deep, start: at(-1, 23, 10), end: at(0, 1))]
        )
        let corrected = SleepSession(bedtime: at(-1, 22), wake: at(0, 6), source: .manual, note: "n", reviewed: true)
        XCTAssertEqual(SleepMerge.adopting(corrected, health), corrected)

        let pressed = SleepSession(bedtime: at(-1, 23), wake: at(0, 7), source: .manual, note: "n")
        let merged = SleepMerge.adopting(pressed, health)
        XCTAssertEqual(merged.source, .health)
        XCTAssertEqual(merged.stages.count, 1)
        XCTAssertEqual(merged.note, "n", "the note was lost in the merge")

        let opened = SleepSession(bedtime: at(-1, 23), wake: at(0, 9, 40), source: .pickup, basis: .use)
        XCTAssertEqual(SleepMerge.adopting(opened, health).wake, at(0, 6, 50))
    }

    // MARK: - Any week, any habit of opening the app

    /// A seeded generator, so a week that fails is the same week next time.
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// One made-up night: scrolling before it, wakings inside it, and scrolling
    /// after it, with the times it was really asleep between.
    private func madeUpNight(_ wakeDay: Int, dice: inout Dice) -> (samples: [MotionSample], bed: Date, wake: Date) {
        func minutes(_ range: ClosedRange<Int>) -> TimeInterval {
            TimeInterval(Int.random(in: range, using: &dice) * 60)
        }
        let bed = at(wakeDay - 1, 22, 30).addingTimeInterval(minutes(0...150))
        let wake = at(wakeDay, 6, 15).addingTimeInterval(minutes(0...180))
        var samples = day(wakeDay - 1)
        samples.append(MotionSample(start: at(wakeDay - 1, 20), kind: .active))
        var cursor = at(wakeDay - 1, 20, 10)
        while cursor < bed {
            samples.append(MotionSample(start: cursor, kind: .handled))
            let pause = min(bed, cursor.addingTimeInterval(minutes(8...25)))
            if pause < bed { samples.append(MotionSample(start: pause, kind: .still)) }
            cursor = pause.addingTimeInterval(minutes(1...6))
        }
        samples.append(MotionSample(start: bed, kind: .still))
        for hour in [1, 3] where Bool.random(using: &dice) {
            let up = at(wakeDay, hour, 30).addingTimeInterval(minutes(0...40))
            samples.append(MotionSample(start: up, kind: Bool.random(using: &dice) ? .active : .handled))
            samples.append(MotionSample(start: up.addingTimeInterval(minutes(1...20)), kind: .still))
        }
        samples.append(MotionSample(start: wake, kind: .handled))
        samples.append(MotionSample(start: wake.addingTimeInterval(minutes(6...40)), kind: .active))
        return (samples, bed, wake)
    }

    @MainActor
    func testTheLogDoesNotDependOnWhenTheAppWasOpened() async throws {
        for seed in 1...40 {
            var dice = Dice(state: UInt64(seed))
            let nights = (-4...0).map { madeUpNight($0, dice: &dice) }
            let phone = Phone()
            phone.samples = nights.flatMap(\.samples)

            func start() throws {
                try? FileManager.default.removeItem(at: folder)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }

            try start()
            let once = open(phone, at: at(0, 21))
            await once.refresh()
            let expected = once.sessions.filter { $0.kind == .night }

            // The same week, opened up to thirty times at any hour, sometimes by
            // the probe and sometimes left in the background.
            try start()
            let times = (0..<30)
                .map { _ in at(-4, 0).addingTimeInterval(TimeInterval(Int.random(in: 0...(4 * 1440 + 1200), using: &dice) * 60)) }
                .sorted()
            for time in times {
                let store = open(phone, at: time)
                if Bool.random(using: &dice) {
                    await store.refresh()
                    store.noteBackground()
                } else {
                    _ = await store.probe(time)
                }
            }
            let last = open(phone, at: at(0, 21))
            await last.refresh()
            let found = last.sessions.filter { $0.kind == .night }

            XCTAssertEqual(expected.count, 5, "seed \(seed)")
            XCTAssertEqual(found.map(\.bedtime), expected.map(\.bedtime), "seed \(seed)")
            XCTAssertEqual(found.map(\.wake), expected.map(\.wake), "seed \(seed)")
            for (session, night) in zip(expected, nights.reversed()) {
                // The last pause in the scrolling can run straight into bed.
                XCTAssertEqual(session.bedtime.timeIntervalSince(night.bed), 0, accuracy: 6 * 60, "seed \(seed)")
                XCTAssertEqual(session.wake, night.wake, "seed \(seed)")
            }
            for session in last.sessions {
                XCTAssertTrue(SessionRules.covering(session, in: last.sessions).isEmpty, "seed \(seed): counted twice")
                XCTAssertGreaterThanOrEqual(session.asleep, 0)
                XCTAssertLessThanOrEqual(session.asleep, session.window)
            }
        }
    }

    /// Twice a year a night is an hour shorter or longer than its clock times.
    /// Every night of a year, opened at two in the afternoon, has to come out as
    /// it was slept, and a time put back in the editor has to land where it was.
    @MainActor
    func testEveryNightOfAYearSurvivesTheClocksChanging() async throws {
        let first = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 2)))
        for offset in 0..<365 {
            let wakeDay = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: first))
            let bedDay = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: wakeDay))
            func on(_ day: Date, _ hour: Int) throws -> Date {
                try XCTUnwrap(calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day))
            }
            let bed = try on(bedDay, 23)
            let wake = try on(wakeDay, 7)
            let opened = try on(wakeDay, 14)

            let phone = Phone()
            phone.samples = [
                MotionSample(start: try on(bedDay, 12), kind: .active),
                MotionSample(start: bed, kind: .still),
                MotionSample(start: wake, kind: .active)
            ]
            let store = Store(
                folder: folder.appendingPathComponent("\(offset)"),
                schedule: { _ in },
                motion: phone,
                notifier: Messages(),
                clock: { opened }
            )
            await store.refresh()
            let night = try XCTUnwrap(store.sessions.first, "\(wakeDay): no night")
            XCTAssertEqual(store.sessions.count, 1, "\(wakeDay)")
            XCTAssertEqual(night.bedtime.timeIntervalSince(bed), 0, accuracy: 60, "\(wakeDay): bedtime")
            XCTAssertEqual(night.wake.timeIntervalSince(wake), 0, accuracy: 60, "\(wakeDay): wake")
            XCTAssertEqual(night.asleep, wake.timeIntervalSince(bed), accuracy: 60, "\(wakeDay): asleep")

            var draft = NightDraft(night: night)
            draft.setBedClock(try on(wakeDay, 22))
            draft.setBedClock(bed)
            draft.setWakeClock(try on(wakeDay, 9))
            draft.setWakeClock(wake)
            // Where the clocks go back at midnight 23:00 comes twice, and a
            // clock cannot say which was meant. Either is what was typed.
            XCTAssertEqual(calendar.component(.hour, from: draft.bedtime), 23, "\(wakeDay)")
            XCTAssertEqual(calendar.component(.minute, from: draft.bedtime), 0, "\(wakeDay)")
            XCTAssertEqual(
                draft.bedtime.timeIntervalSince(bed), 0, accuracy: 3600,
                "\(wakeDay): the editor moved the bedtime"
            )
            XCTAssertEqual(draft.wake, wake, "\(wakeDay): the editor moved the wake")
        }
    }
}
