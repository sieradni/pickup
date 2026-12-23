import Foundation
import XCTest

/// Fixed-input checks for the windows the app proposes. Every date is built from
/// today's midnight so the assertions hold in any time zone.
final class SuggestionChecks: XCTestCase {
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

    /// Five nights ending three days ago, so today is left open.
    private func history() -> [SleepSession] {
        (3...7).map { offset in
            SleepSession(
                bedtime: at(-offset, 23),
                wake: at(-offset + 1, 7),
                source: .pickup
            )
        }
    }

    // MARK: - Nights

    func testHistorySuggestsTheUsualWindow() {
        let options = SleepSuggestions.nightOptions(
            for: at(0, 0),
            sessions: history(),
            goalHours: 8,
            now: at(0, 12)
        )
        let first = options.first

        XCTAssertEqual(first?.bedtime, at(-1, 23))
        XCTAssertEqual(first?.wake, at(0, 7))
        XCTAssertEqual(first?.kind, .night)
        XCTAssertEqual(first?.basis, .history(nights: 5))
        XCTAssertTrue(first?.reason.contains("5") ?? false)
        XCTAssertEqual(options.count, 1, "the usual night and the last one are the same window")
    }

    /// A night that starts before midnight still belongs to the day it woke on.
    func testSuggestionLandsOnTheWakeDay() {
        let sessions = (2...5).map { offset in
            SleepSession(
                bedtime: at(-offset, 22, 30),
                wake: at(-offset + 1, 6, 30),
                source: .pickup
            )
        }
        let first = SleepSuggestions.nightOptions(
            for: at(0, 0),
            sessions: sessions,
            goalHours: 8,
            now: at(0, 12)
        ).first

        XCTAssertEqual(first?.bedtime, at(-1, 22, 30))
        XCTAssertEqual(first?.wake, at(0, 6, 30))
        XCTAssertEqual(
            first.map { calendar.startOfDay(for: $0.wake) },
            calendar.startOfDay(for: at(0, 0))
        )
    }

    func testSnappedTimesAreOfferedWhenTheDayIsOpen() {
        let sessions = [
            SleepSession(bedtime: at(-4, 22, 57), wake: at(-3, 6, 58), source: .pickup),
            SleepSession(bedtime: at(-3, 23, 1), wake: at(-2, 7, 2), source: .pickup),
            SleepSession(bedtime: at(-2, 23, 4), wake: at(-1, 7, 3), source: .pickup)
        ]
        guard let first = SleepSuggestions.nightOptions(
            for: at(0, 0),
            sessions: sessions,
            goalHours: 8,
            now: at(0, 12)
        ).first else {
            return XCTFail("no suggestion")
        }
        XCTAssertEqual(calendar.component(.minute, from: first.bedtime) % 5, 0)
        XCTAssertEqual(calendar.component(.minute, from: first.wake) % 5, 0)
        XCTAssertEqual(first.bedtime, at(-1, 23))
        XCTAssertEqual(first.wake, at(0, 7))
    }

    func testWithoutHistoryTheGoalFillsInTheNight() {
        let options = SleepSuggestions.nightOptions(
            for: at(0, 0),
            sessions: [],
            goalHours: 8,
            now: at(0, 12)
        )

        XCTAssertEqual(options.count, 1)
        XCTAssertEqual(options.first?.bedtime, at(-1, 23))
        XCTAssertEqual(options.first?.wake, at(0, 7))
        XCTAssertEqual(options.first?.basis, .goal(hours: 8))
        XCTAssertTrue(options.first?.reason.contains("goal") ?? false)
    }

    /// Before a night could plausibly be over, there is nothing to add.
    func testNoSuggestionBeforeTheNightCouldHaveEnded() {
        XCTAssertTrue(
            SleepSuggestions.nightOptions(
                for: at(0, 0),
                sessions: history(),
                goalHours: 8,
                now: at(0, 4)
            ).isEmpty
        )
    }

    /// A running session is the night; a guess must never be offered on top of it.
    func testARunningSessionNeedsNoGuess() {
        XCTAssertTrue(
            SleepSuggestions.nightOptions(
                for: at(0, 0),
                sessions: history(),
                goalHours: 8,
                now: at(0, 12),
                phoneDown: at(0, 1)
            ).isEmpty
        )
    }

    func testASuggestionNeverCoversARecordedSession() {
        var sessions = history()
        sessions.append(SleepSession(bedtime: at(-1, 23), wake: at(0, 7), source: .pickup))

        let options = SleepSuggestions.nightOptions(
            for: at(0, 0),
            sessions: sessions,
            goalHours: 8,
            now: at(0, 12)
        )

        for option in options {
            let record = SleepSession(bedtime: option.bedtime, wake: option.wake, source: .manual)
            XCTAssertTrue(SessionRules.covering(record, in: sessions).isEmpty)
        }
        XCTAssertTrue(options.isEmpty, "today already has its night")
    }

    func testALastPickupCanStandInForHistory() {
        let options = SleepSuggestions.nightOptions(
            for: at(0, 0),
            sessions: [],
            goalHours: 8,
            now: at(0, 12),
            lastActive: at(0, 0, 40)
        )
        let first = options.first

        XCTAssertEqual(first?.basis, .phone)
        XCTAssertEqual(first?.bedtime, at(0, 0, 40))
        XCTAssertEqual(first?.wake, at(0, 8, 40))
        XCTAssertTrue(first?.reason.contains("phone") ?? false)
    }

    /// History that no plausible night can be drawn from still leaves the goal
    /// to start from, instead of an editor with no suggestion at all.
    func testAnImpossibleHistoryFallsBackToTheGoal() {
        let sessions = (2...4).map { offset in
            SleepSession(
                bedtime: at(-offset, 19),
                wake: at(-offset + 1, 10),
                source: .pickup
            )
        }
        let first = SleepSuggestions.nightOptions(
            for: at(0, 0),
            sessions: sessions,
            goalHours: 8,
            now: at(0, 12)
        ).first

        XCTAssertEqual(first?.basis, .goal(hours: 8))
        XCTAssertEqual(first?.bedtime, at(-1, 23))
        XCTAssertEqual(first?.wake, at(0, 7))
    }

    // MARK: - Naps

    func testNapSuggestionFollowsTheNapsBeingTaken() {
        let sessions = [
            SleepSession(bedtime: at(-2, 13), wake: at(-2, 13, 40), source: .manual),
            SleepSession(bedtime: at(-1, 13, 30), wake: at(-1, 14, 10), source: .manual)
        ]
        let options = SleepSuggestions.napOptions(for: at(0, 0), sessions: sessions, now: at(0, 16))
        guard let first = options.first else {
            return XCTFail("no nap suggested")
        }

        XCTAssertEqual(first.kind, .nap)
        XCTAssertEqual(first.basis, .history(nights: 2))
        XCTAssertEqual(first.bedtime, at(0, 13, 15))
        XCTAssertEqual(first.window, 40 * 60, accuracy: 1)
        XCTAssertLessThan(first.window, SessionKind.napCeiling)
    }

    func testTheFirstNapFallsBackToTheAfternoonSlot() {
        let first = SleepSuggestions.napOptions(for: at(-1, 0), sessions: [], now: at(0, 12)).first

        XCTAssertEqual(first?.bedtime, at(-1, 13, 30))
        XCTAssertEqual(first?.wake, at(-1, 14))
        XCTAssertEqual(first?.basis, .standard)
    }

    func testANapIsNeverOfferedInTheFutureOrOverAnotherSession() {
        XCTAssertTrue(
            SleepSuggestions.napOptions(for: at(1, 0), sessions: [], now: at(0, 12)).isEmpty
        )

        let night = SleepSession(bedtime: at(-1, 23), wake: at(0, 7), source: .pickup)
        let cover = SleepSession(bedtime: at(0, 13), wake: at(0, 15), source: .manual)
        let options = SleepSuggestions.napOptions(for: at(0, 0), sessions: [night, cover], now: at(0, 16))

        for option in options {
            let record = SleepSession(bedtime: option.bedtime, wake: option.wake, source: .manual)
            XCTAssertTrue(SessionRules.covering(record, in: [night, cover]).isEmpty)
            XCTAssertLessThan(option.window, SessionKind.napCeiling)
        }
    }

    /// The last nap's own time is taken, so what is offered is another time and
    /// must not be called the last nap.
    func testANapMovedOutOfTheWayIsNotCalledTheLastOne() {
        let nap = SleepSession(bedtime: at(0, 10, 40), wake: at(0, 11, 50), source: .manual)
        let options = SleepSuggestions.napOptions(for: at(0, 0), sessions: [nap], now: at(0, 16))
        XCTAssertFalse(options.isEmpty)
        for option in options {
            XCTAssertNotEqual(option.label, "Last nap")
            XCTAssertFalse(option.reason.contains("same times"))
            XCTAssertLessThanOrEqual(option.wake, nap.bedtime)
        }
    }
}
