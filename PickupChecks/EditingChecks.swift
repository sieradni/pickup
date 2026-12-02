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

    // MARK: - Window and sleep

    func testShrinkingTheWindowClampsAnUnmeasuredSleep() {
        var night = draft(bed: at(0, 23), wake: at(1, 7))
        let before = night.window
        night.moveWake(by: -3 * 3600)
        XCTAssertEqual(night.window, before - 3 * 3600, accuracy: 1)
        XCTAssertEqual(night.asleep, night.window, accuracy: 1)
    }

    func testShrinkingTheWindowKeepsAMeasuredSleep() {
        var night = draft(bed: at(0, 23), wake: at(1, 7), asleep: 6 * 3600)
        let before = night.window
        night.moveWake(by: -5 * 3600)
        XCTAssertEqual(night.window, before - 5 * 3600, accuracy: 1)
        XCTAssertEqual(night.asleep, min(6 * 3600, night.window), accuracy: 1)
    }

    func testMovingBedKeepsSleepAndReportsTheAwakeTime() {
        var night = draft(bed: at(0, 23), wake: at(1, 7), asleep: 7 * 3600)
        let before = night.window
        night.moveBed(by: -30 * 60)
        XCTAssertEqual(night.window, before + 30 * 60, accuracy: 1)
        XCTAssertEqual(night.asleep, 7 * 3600, accuracy: 1)
        XCTAssertEqual(night.awake, night.window - night.asleep, accuracy: 1)
        XCTAssertEqual(night.efficiency, 7.0 / (before / 3600 + 0.5), accuracy: 0.0001)
    }

    func testSleepCannotExceedTheWindow() {
        var night = draft(bed: at(0, 23), wake: at(1, 7), asleep: 4 * 3600)
        night.setSlept(10 * 3600)
        XCTAssertEqual(night.asleep, night.window, accuracy: 1)
        night.setSlept(-600)
        XCTAssertEqual(night.asleep, 0, accuracy: 1)
    }

    func testWindowSetterMovesTheWake() {
        var night = draft(bed: at(0, 22), wake: at(1, 6))
        night.setWindow(hours: 7.5)
        XCTAssertEqual(night.wake, at(1, 5, 30))
        XCTAssertEqual(night.asleep, 7.5 * 3600, accuracy: 1)
    }

    // MARK: - Another day

    func testShiftDayKeepsTheClockTimes() {
        var night = draft(bed: at(0, 23), wake: at(1, 7))
        night.shiftDay(to: at(4, 12))
        XCTAssertEqual(night.wake, at(4, 7))
        XCTAssertEqual(night.bedtime, at(3, 23))
        XCTAssertEqual(night.day, calendar.startOfDay(for: at(4, 0)))
    }

    func testShiftDayByMovesForwardThenBack() {
        var night = draft(bed: at(0, 23), wake: at(1, 7))
        night.shiftDay(by: -1)
        XCTAssertEqual(night.wake, at(0, 7))
        XCTAssertEqual(night.bedtime, at(-1, 23))
        night.shiftDay(by: 1)
        XCTAssertEqual(night.wake, at(1, 7))
    }

    // MARK: - Validation

    func testFutureWakeIsRejected() {
        let night = draft(bed: at(0, 23), wake: at(1, 7))
        XCTAssertEqual(night.validate(in: [], now: at(0, 12)), .wakeInFuture)
    }

    func testShortAndLongWindowsAreRejected() {
        let short = draft(bed: at(0, 23), wake: at(0, 23, 30))
        XCTAssertEqual(short.validate(in: [], now: at(1, 12)), .windowTooShort)

        let long = draft(bed: at(0, 12), wake: at(1, 12, 30))
        XCTAssertEqual(long.validate(in: [], now: at(2, 12)), .windowTooLong)
    }

    func testTakenDayIsAConflictButTheNightItselfIsNot() {
        let existing = SleepNight(bedtime: at(0, 23), wake: at(1, 7), source: .pickup)
        let fresh = draft(bed: at(0, 22), wake: at(1, 6))
        XCTAssertEqual(fresh.validate(in: [existing], now: at(1, 12)), .dayTaken)

        var same = NightDraft(night: existing)
        same.moveWake(by: 15 * 60)
        XCTAssertNil(same.validate(in: [existing], now: at(1, 12)))
    }

    func testSavedDraftBecomesACompleteNight() {
        var night = draft(bed: at(0, 23), wake: at(1, 7), asleep: 6 * 3600)
        night.note = "woke at 3 for an hour"
        let saved = night.night(existing: nil)
        XCTAssertEqual(saved.bedtime, at(0, 23))
        XCTAssertEqual(saved.wake, at(1, 7))
        XCTAssertEqual(saved.asleep, 6 * 3600, accuracy: 1)
        XCTAssertEqual(saved.note, "woke at 3 for an hour")
        XCTAssertEqual(saved.source, .manual)
        XCTAssertEqual(saved.day, calendar.startOfDay(for: at(1, 0)))
    }

    // MARK: - Notes on disk

    func testNoteRoundTripsAndOlderNightsDecodeEmpty() throws {
        let night = SleepNight(
            bedtime: at(0, 23),
            wake: at(1, 7),
            source: .manual,
            note: "travel"
        )
        let data = try JSONEncoder().encode(night)
        let decoded = try JSONDecoder().decode(SleepNight.self, from: data)
        XCTAssertEqual(decoded.note, "travel")
        XCTAssertEqual(decoded.asleep, night.asleep, accuracy: 1)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "note")
        let legacy = try JSONDecoder().decode(
            SleepNight.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertEqual(legacy.note, "")
    }

    // MARK: - Analysis of typed-in nights

    func testCoverageCountsDaysWithoutNights() {
        let nights = (1...3).map { offset in
            SleepNight(bedtime: at(-offset, 23), wake: at(1 - offset, 7), source: .manual)
        }
        let coverage = Stats.coverage(nights, days: 30, now: at(0, 12))
        XCTAssertEqual(coverage ?? -1, 3.0 / 30.0, accuracy: 0.0001)
        XCTAssertNil(Stats.coverage(nights, days: 0, now: at(0, 12)))
    }

    func testEfficiencyFollowsTheEditedWindow() {
        let nights = [
            SleepNight(bedtime: at(0, 23), wake: at(1, 7), asleep: 6 * 3600, source: .manual),
            SleepNight(bedtime: at(1, 23), wake: at(2, 7), asleep: 8 * 3600, source: .manual)
        ]
        let expected = (6 * 3600.0 + 8 * 3600.0) / (nights[0].window + nights[1].window)
        XCTAssertEqual(Stats.efficiency(nights) ?? -1, expected, accuracy: 0.0001)
        XCTAssertNil(Stats.efficiency([]))
    }

    func testTimelineDaysRunOldestToNewest() {
        let days = Stats.days(3, now: at(0, 12))
        XCTAssertEqual(days.count, 3)
        XCTAssertEqual(days.last, calendar.startOfDay(for: at(0, 0)))
        XCTAssertEqual(days.first, calendar.startOfDay(for: at(-2, 0)))
    }
}
