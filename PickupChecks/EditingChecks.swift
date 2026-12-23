import Foundation
import XCTest

/// Fixed-input checks for the rules the manual editor relies on. Every date is
/// built from today's midnight so the assertions hold in any time zone.
final class EditingChecks: XCTestCase {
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

    private func draft(bed: Date, wake: Date, asleep: TimeInterval? = nil) -> NightDraft {
        NightDraft(bedtime: bed, wake: wake, asleep: asleep)
    }

    // MARK: - Starting point

    func testBlankStartsTheEveningBeforeAndLastsEightHours() {
        let blank = NightDraft.blank(for: at(0, 0), now: at(0, 12))
        XCTAssertEqual(blank.bedtime, at(-1, 23))
        XCTAssertEqual(blank.wake, at(0, 7))
        XCTAssertEqual(blank.asleep, blank.window, accuracy: 1)
        XCTAssertEqual(blank.source, .manual)
        XCTAssertEqual(blank.kind, .night)
        XCTAssertNil(blank.id)
    }

    func testBlankForTodayEndsNowBeforeMorning() {
        let blank = NightDraft.blank(for: at(0, 0), now: at(0, 3, 20))
        XCTAssertEqual(blank.wake, at(0, 3, 20))
        XCTAssertNil(blank.validate(in: [], now: at(0, 3, 20)))
    }

    func testBlankForADayThatIsOverIsAWholeNight() {
        let blank = NightDraft.blank(for: at(0, 0), now: at(0, 22, 30))
        XCTAssertEqual(blank.bedtime, at(-1, 23))
        XCTAssertEqual(blank.wake, at(0, 7))
        XCTAssertLessThanOrEqual(blank.window, NightDraft.longest)
        XCTAssertNil(blank.validate(in: [], now: at(0, 22, 30)))
    }

    func testBlankNeverSeedsMoreThanOneNight() {
        // A wake still ahead is clamped to now's clock time on the chosen day,
        // which can leave the default 23:00 bedtime nearly a day back.
        let blank = NightDraft.blank(for: at(1, 0), now: at(0, 22, 30))
        XCTAssertEqual(blank.window, NightDraft.seeded, accuracy: 1)
        XCTAssertEqual(blank.bedtime, blank.wake.addingTimeInterval(-NightDraft.seeded))
        XCTAssertLessThanOrEqual(blank.window, NightDraft.longest)
    }

    // MARK: - Naps

    func testNapDraftIsShortAndPinnedToNap() {
        let nap = NightDraft.nap(for: at(1, 0), now: at(1, 20))
        XCTAssertEqual(nap.kind, .nap)
        XCTAssertTrue(nap.kindPinned)
        XCTAssertEqual(nap.wake, at(1, 14))
        XCTAssertEqual(nap.window, NightDraft.napLength, accuracy: 1)
        XCTAssertNil(nap.validate(in: [], now: at(1, 20)))
    }

    func testNapDraftBeforeTheAfternoonEndsNow() {
        let nap = NightDraft.nap(for: at(0, 0), now: at(0, 10, 15))
        XCTAssertEqual(nap.wake, at(0, 10, 15))
        XCTAssertEqual(nap.window, NightDraft.napLength, accuracy: 1)
        XCTAssertEqual(nap.kind, .nap)
        XCTAssertNil(nap.validate(in: [], now: at(0, 10, 15)))
    }

    /// The whole point: a day can hold a night and a nap.
    func testANapMayShareTheDayWithItsNight() {
        let night = SleepSession(bedtime: at(0, 23), wake: at(1, 7), source: .pickup)
        let nap = NightDraft.nap(for: at(1, 0), now: at(1, 20))

        XCTAssertEqual(nap.day, night.day)
        XCTAssertNil(nap.validate(in: [night], now: at(1, 20)))
        XCTAssertEqual(nap.night(existing: nil).kind, .nap)
    }

    func testANapCannotCoverTheNight() {
        let night = SleepSession(bedtime: at(0, 23), wake: at(1, 7), source: .pickup)
        let dawn = NightDraft(bedtime: at(1, 6), wake: at(1, 6, 30), kind: .nap)
        XCTAssertEqual(dawn.validate(in: [night], now: at(1, 12)), .overlapsExisting)
    }

    // MARK: - Window and sleep

    func testShrinkingTheWindowClampsAnUnmeasuredSleep() {
        var session = draft(bed: at(0, 23), wake: at(1, 7))
        let before = session.window
        session.moveWake(by: -3 * 3600)
        XCTAssertEqual(session.window, before - 3 * 3600, accuracy: 1)
        XCTAssertEqual(session.asleep, session.window, accuracy: 1)
    }

    func testShrinkingTheWindowKeepsAMeasuredSleep() {
        var session = draft(bed: at(0, 23), wake: at(1, 7), asleep: 6 * 3600)
        let before = session.window
        session.moveWake(by: -5 * 3600)
        XCTAssertEqual(session.window, before - 5 * 3600, accuracy: 1)
        XCTAssertEqual(session.asleep, min(6 * 3600, session.window), accuracy: 1)
    }

    func testMovingBedKeepsSleepAndReportsTheAwakeTime() {
        var session = draft(bed: at(0, 23), wake: at(1, 7), asleep: 7 * 3600)
        let before = session.window
        session.moveBed(by: -30 * 60)
        XCTAssertEqual(session.window, before + 30 * 60, accuracy: 1)
        XCTAssertEqual(session.asleep, 7 * 3600, accuracy: 1)
        XCTAssertEqual(session.awake, session.window - session.asleep, accuracy: 1)
        XCTAssertEqual(session.efficiency, 7.0 / (before / 3600 + 0.5), accuracy: 0.0001)
    }

    func testSleepCannotExceedTheWindow() {
        var session = draft(bed: at(0, 23), wake: at(1, 7), asleep: 4 * 3600)
        session.setSlept(10 * 3600)
        XCTAssertEqual(session.asleep, session.window, accuracy: 1)
        session.setSlept(-600)
        XCTAssertEqual(session.asleep, 0, accuracy: 1)
    }

    func testWindowSetterMovesTheWake() {
        var session = draft(bed: at(0, 22), wake: at(1, 6))
        session.setWindow(hours: 7.5)
        XCTAssertEqual(session.wake, at(1, 5, 30))
        XCTAssertEqual(session.asleep, 7.5 * 3600, accuracy: 1)
    }

    func testAnUnpinnedKindFollowsTheWindowAndAPinnedOneDoesNot() {
        var session = draft(bed: at(0, 22), wake: at(1, 6))
        XCTAssertEqual(session.kind, .night)
        session.moveWake(by: -6 * 3600)
        XCTAssertEqual(session.kind, .nap)

        var nap = NightDraft.nap(for: at(1, 0), now: at(1, 20))
        nap.setWindow(hours: 8)
        XCTAssertEqual(nap.kind, .nap)
    }

    // MARK: - Another day

    /// A clock has no date on it. Going to bed after midnight instead of before
    /// it is a shorter night, never a thirty hour one.
    func testAClockTimeLandsOnTheRightSideOfMidnight() {
        var draft = NightDraft(bedtime: at(-1, 23), wake: at(0, 7))
        draft.setBedClock(at(-1, 0, 30))
        XCTAssertEqual(draft.bedtime, at(0, 0, 30))
        XCTAssertEqual(draft.asleep, 6.5 * 3600, accuracy: 1)

        draft.setBedClock(at(0, 22))
        XCTAssertEqual(draft.bedtime, at(-1, 22))

        draft.setWakeClock(at(0, 21))
        XCTAssertEqual(draft.wake, at(0, 21))
        XCTAssertEqual(draft.bedtime, at(-1, 22))
        draft.setWakeClock(at(0, 23))
        XCTAssertEqual(draft.bedtime, at(0, 22), "the bedtime was left a day behind")
        XCTAssertEqual(draft.kind, .nap)
    }

    /// The kind follows the times, so shortening a night never ends in an error
    /// about a switch.
    func testTheKindFollowsTheTimesInTheEditor() {
        var draft = NightDraft.nap(for: at(-1, 0), now: at(0, 12))
        XCTAssertEqual(draft.kind, .nap)
        draft.setBedClock(at(-1, 9))
        XCTAssertEqual(draft.kind, .night)
        XCTAssertNil(draft.validate(in: [], now: at(0, 12)))
        draft.setBedClock(at(-1, 13))
        XCTAssertEqual(draft.kind, .nap)
        XCTAssertNil(draft.validate(in: [], now: at(0, 12)))
    }

    func testAnAfternoonNapIsDrawnInTheAfternoon() {
        let night = SleepSession(bedtime: at(-1, 23), wake: at(0, 7), source: .manual)
        let nap = SleepSession(bedtime: at(0, 14), wake: at(0, 15), source: .manual)

        XCTAssertEqual(TimelineScale([night]).hours, 18)
        let scale = TimelineScale([night, nap])
        XCTAssertEqual(scale.hours, 24)
        XCTAssertEqual(scale.span(nap).from, 20, accuracy: 0.001)
        XCTAssertEqual(scale.span(nap).to, 21, accuracy: 0.001)
        XCTAssertEqual(TimelineScale.clock(20), 14)
        XCTAssertEqual(scale.span(night).from, 5, accuracy: 0.001)
    }

    /// Late means after one in the morning, on an axis that starts at 18:00.
    func testLateNightsAreComparedWithEarlierOnes() {
        let sessions = (1...10).map { offset in
            offset % 2 == 0
                ? SleepSession(bedtime: at(-offset, 2), wake: at(-offset, 7), source: .manual)
                : SleepSession(bedtime: at(-offset - 1, 23), wake: at(-offset, 7), source: .manual)
        }
        let late = Insights.build(sessions, goalHours: 8, now: at(0, 12)).first { $0.id == "late" }
        XCTAssertEqual(late?.value, "−3.0h")
        XCTAssertEqual(late?.text, "You sleep 3h 00m less when you go to bed after 1 in the morning.")
    }

    /// A guess has to read as one, and a measured time as measured.
    func testARowSaysHowItKnows() {
        var night = SleepSession(bedtime: at(-1, 23), wake: at(0, 7), source: .pickup, basis: .motion)
        XCTAssertEqual(Provenance.detail(night), "Night · Detected")
        XCTAssertTrue(Provenance.explain(night).contains("lay still"))
        night.basis = .estimate
        XCTAssertEqual(Provenance.detail(night), "Night · Estimated")
        XCTAssertTrue(Provenance.explain(night).contains("usual time"))
        night.source = .manual
        night.note = "Flight"
        XCTAssertEqual(Provenance.detail(night), "Night · Entered by you · Note")
        let nap = SleepSession(bedtime: at(0, 14), wake: at(0, 15), source: .manual)
        XCTAssertEqual(Provenance.count([night, nap]), "1 night and 1 nap")
        XCTAssertEqual(Provenance.count([nap]), "1 nap")
        XCTAssertEqual(Provenance.count([]), "0 nights")
    }

    func testShiftDayKeepsTheClockTimes() {
        var session = draft(bed: at(0, 23), wake: at(1, 7))
        session.shiftDay(to: at(4, 12))
        XCTAssertEqual(session.wake, at(4, 7))
        XCTAssertEqual(session.bedtime, at(3, 23))
        XCTAssertEqual(session.day, calendar.startOfDay(for: at(4, 0)))
    }

    func testShiftDayByMovesForwardThenBack() {
        var session = draft(bed: at(0, 23), wake: at(1, 7))
        session.shiftDay(by: -1)
        XCTAssertEqual(session.wake, at(0, 7))
        XCTAssertEqual(session.bedtime, at(-1, 23))
        session.shiftDay(by: 1)
        XCTAssertEqual(session.wake, at(1, 7))
    }

    // MARK: - Validation

    func testFutureWakeIsRejected() {
        let session = draft(bed: at(0, 23), wake: at(1, 7))
        XCTAssertEqual(session.validate(in: [], now: at(0, 12)), .wakeInFuture)
    }

    func testShortAndLongWindowsAreRejected() {
        let short = draft(bed: at(0, 23), wake: at(0, 23, 10))
        XCTAssertEqual(short.validate(in: [], now: at(1, 12)), .windowTooShort)

        let long = draft(bed: at(0, 12), wake: at(1, 12, 30))
        XCTAssertEqual(long.validate(in: [], now: at(2, 12)), .windowTooLong)
    }

    /// The window is what tells a nap from a night everywhere else, so the kind
    /// cannot be left carrying a length it does not fit.
    func testAKindCannotCarryAWindowItDoesNotFit() {
        let longNap = NightDraft(bedtime: at(0, 13), wake: at(0, 18), kind: .nap)
        XCTAssertEqual(longNap.validate(in: [], now: at(0, 20)), .napTooLong)

        let shortNight = NightDraft(bedtime: at(0, 13), wake: at(0, 15), kind: .night)
        XCTAssertEqual(shortNight.validate(in: [], now: at(0, 20)), .nightTooShort)

        let nap = NightDraft(bedtime: at(0, 13), wake: at(0, 14), kind: .nap)
        XCTAssertNil(nap.validate(in: [], now: at(0, 20)))

        let night = NightDraft(bedtime: at(0, 1), wake: at(0, 4), kind: .night)
        XCTAssertNil(night.validate(in: [], now: at(0, 12)))
    }

    func testOverlappingSessionIsAConflictButItsOwnTimesAreNot() {
        let existing = SleepSession(bedtime: at(0, 23), wake: at(1, 7), source: .pickup)
        let fresh = draft(bed: at(0, 22), wake: at(1, 6))
        XCTAssertEqual(fresh.validate(in: [existing], now: at(1, 12)), .overlapsExisting)

        var same = NightDraft(night: existing)
        same.moveWake(by: 15 * 60)
        XCTAssertNil(same.validate(in: [existing], now: at(1, 12)))
    }

    func testSavedDraftBecomesACompleteSession() {
        var session = draft(bed: at(0, 23), wake: at(1, 7), asleep: 6 * 3600)
        session.note = "woke at 3 for an hour"
        let saved = session.night(existing: nil)
        XCTAssertEqual(saved.bedtime, at(0, 23))
        XCTAssertEqual(saved.wake, at(1, 7))
        XCTAssertEqual(saved.asleep, 6 * 3600, accuracy: 1)
        XCTAssertEqual(saved.note, "woke at 3 for an hour")
        XCTAssertEqual(saved.source, .manual)
        XCTAssertEqual(saved.kind, .night)
        XCTAssertEqual(saved.day, calendar.startOfDay(for: at(1, 0)))
    }

    // MARK: - Starting from a suggestion

    func testASuggestionSeedsACompleteDraft() {
        let suggestion = SleepSuggestion(
            kind: .night,
            bedtime: at(-1, 23),
            wake: at(0, 6, 45),
            basis: .history(nights: 8),
            label: "Your usual night",
            reason: "The middle of your last 8 nights."
        )
        let seeded = NightDraft(suggestion: suggestion)

        XCTAssertEqual(seeded.bedtime, at(-1, 23))
        XCTAssertEqual(seeded.wake, at(0, 6, 45))
        XCTAssertEqual(seeded.asleep, seeded.window, accuracy: 1)
        XCTAssertEqual(seeded.kind, .night)
        XCTAssertTrue(seeded.kindPinned)
        XCTAssertTrue(seeded.matches(suggestion))
        XCTAssertNil(seeded.validate(in: [], now: at(0, 12)))
    }

    func testResettingToASuggestionRestoresItsWindow() {
        let suggestion = SleepSuggestion(
            kind: .night,
            bedtime: at(-1, 22, 30),
            wake: at(0, 6, 30),
            basis: .recent(day: at(0, 0)),
            label: "Last night",
            reason: "The same times as your last night."
        )
        var seeded = NightDraft(suggestion: suggestion)
        seeded.moveWake(by: 45 * 60)
        XCTAssertFalse(seeded.matches(suggestion))

        seeded.apply(suggestion)
        XCTAssertEqual(seeded.wake, at(0, 6, 30))
        XCTAssertEqual(seeded.asleep, seeded.window, accuracy: 1)
        XCTAssertTrue(seeded.matches(suggestion))
    }

    func testASuggestedNapStaysANapWhenWidened() {
        let suggestion = SleepSuggestion(
            kind: .nap,
            bedtime: at(0, 13),
            wake: at(0, 13, 30),
            basis: .standard,
            label: "An afternoon nap",
            reason: "Half an hour, to fill in a rest you remember."
        )
        var seeded = NightDraft(suggestion: suggestion)

        XCTAssertEqual(seeded.kind, .nap)
        seeded.setWindow(hours: 5)
        XCTAssertEqual(seeded.kind, .nap)
    }

    // MARK: - Notes on disk

    func testNoteRoundTripsAndOlderSessionsDecodeEmpty() throws {
        let session = SleepSession(
            bedtime: at(0, 23),
            wake: at(1, 7),
            source: .manual,
            note: "travel"
        )
        let data = try JSONEncoder().encode(session)
        let decoded = try JSONDecoder().decode(SleepSession.self, from: data)
        XCTAssertEqual(decoded.note, "travel")
        XCTAssertEqual(decoded.kind, .night)
        XCTAssertEqual(decoded.asleep, session.asleep, accuracy: 1)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "note")
        object.removeValue(forKey: "kind")
        let legacy = try JSONDecoder().decode(
            SleepSession.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertEqual(legacy.note, "")
        XCTAssertEqual(legacy.kind, .night)
    }

    func testReviewedRoundTripsAndOlderSessionsDecodeUnreviewed() throws {
        var session = SleepSession(bedtime: at(-1, 23), wake: at(0, 7), source: .pickup)
        XCTAssertFalse(session.reviewed)
        session.reviewed = true

        let decoded = try JSONDecoder().decode(SleepSession.self, from: JSONEncoder().encode(session))
        XCTAssertTrue(decoded.reviewed)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any])
        object.removeValue(forKey: "reviewed")
        let legacy = try JSONDecoder().decode(
            SleepSession.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertFalse(legacy.reviewed, "a session stored before the flag existed reads as unlooked at")
    }

    func testAMergedNightKeepsTheReviewedFlag() {
        let marked = SleepSession(bedtime: at(-1, 23), wake: at(0, 7), source: .pickup, reviewed: true)
        let health = SleepSession(bedtime: at(-1, 23), wake: at(0, 6, 30), source: .health)

        XCTAssertTrue(SleepMerge.merge(marked, health).reviewed)
        XCTAssertTrue(SleepMerge.merge(health, marked).reviewed)

        // A longer detection wins the window, but not the fact it was accepted.
        let longer = SleepSession(bedtime: at(-1, 21, 30), wake: at(0, 7), source: .pickup)
        XCTAssertGreaterThan(longer.window, marked.window)
        XCTAssertEqual(SleepMerge.merge(marked, longer).window, longer.window, accuracy: 1)
        XCTAssertTrue(SleepMerge.merge(marked, longer).reviewed)
        XCTAssertTrue(SleepMerge.merge(longer, marked).reviewed)
    }

    // MARK: - Analysis of typed-in sessions

    func testCoverageCountsDaysWithoutNights() {
        let sessions = (1...3).map { offset in
            SleepSession(bedtime: at(-offset, 23), wake: at(1 - offset, 7), source: .manual)
        }
        let coverage = Stats.coverage(sessions, days: 30, now: at(0, 12))
        XCTAssertEqual(coverage ?? -1, 3.0 / 30.0, accuracy: 0.0001)
        XCTAssertNil(Stats.coverage(sessions, days: 0, now: at(0, 12)))
    }

    func testCoverageDoesNotCountADayWithOnlyANap() {
        let nap = SleepSession(bedtime: at(0, 13), wake: at(0, 14), source: .manual)
        XCTAssertEqual(Stats.coverage([nap], days: 1, now: at(0, 20)) ?? -1, 0, accuracy: 0.0001)
    }

    func testEfficiencyFollowsTheEditedWindow() {
        let sessions = [
            SleepSession(bedtime: at(0, 23), wake: at(1, 7), asleep: 6 * 3600, source: .manual),
            SleepSession(bedtime: at(1, 23), wake: at(2, 7), asleep: 8 * 3600, source: .manual)
        ]
        let expected = (6 * 3600.0 + 8 * 3600.0) / (sessions[0].window + sessions[1].window)
        XCTAssertEqual(Stats.efficiency(sessions) ?? -1, expected, accuracy: 0.0001)
        XCTAssertNil(Stats.efficiency([]))
    }

    func testTimelineDaysRunOldestToNewest() {
        let days = Stats.days(3, now: at(0, 12))
        XCTAssertEqual(days.count, 3)
        XCTAssertEqual(days.last, calendar.startOfDay(for: at(0, 0)))
        XCTAssertEqual(days.first, calendar.startOfDay(for: at(-2, 0)))
    }

    // MARK: - A day of sessions

    func testADayTotalsItsNightAndNaps() {
        let night = SleepSession(bedtime: at(0, 23), wake: at(1, 5), source: .pickup)
        let nap = SleepSession(bedtime: at(1, 13), wake: at(1, 14), source: .manual)
        let day = SleepDays.on(at(1, 12), in: [night, nap])

        XCTAssertEqual(day?.sessions.count, 2)
        XCTAssertEqual(day?.asleep ?? 0, 7 * 3600, accuracy: 1)
        XCTAssertEqual(day?.naps.count, 1)
        XCTAssertEqual(day?.mainNight?.id, night.id)
        XCTAssertEqual(day?.hasNight, true)

        let debt = Stats.debt([night, nap], goalHours: 8, days: 7, now: at(1, 20))
        XCTAssertEqual(debt, 3600, accuracy: 1)
    }

    func testDailyAverageUsesOneDayPerCalendarDay() {
        let night = SleepSession(bedtime: at(0, 23), wake: at(1, 5), source: .pickup)
        let nap = SleepSession(bedtime: at(1, 13), wake: at(1, 14), source: .manual)
        let average = Stats.dailyAverage([night, nap], days: 1, now: at(1, 20))
        XCTAssertEqual(average, 7 * 3600, accuracy: 1)
    }
}
