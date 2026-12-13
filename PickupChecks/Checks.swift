import Foundation
import XCTest

/// Fixed-input checks for the detection and categorisation rules. Every date is
/// built from today's midnight so the assertions hold in any time zone.
final class DetectionChecks: XCTestCase {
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

    // MARK: - Rest runs

    func testRestSurvivesShortGapAndEndsOnMotion() {
        let samples = [
            MotionSample(start: at(0, 23), kind: .still),
            MotionSample(start: at(1, 1), kind: .unknown),
            MotionSample(start: at(1, 1, 10), kind: .still),
            MotionSample(start: at(1, 7), kind: .active)
        ]
        let runs = RestRuns.detect(samples, until: at(1, 9))

        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.start, at(0, 23))
        XCTAssertEqual(runs.first?.end, at(1, 7))
        XCTAssertEqual(runs.first?.closed, true)
    }

    func testUnknownSampleDoesNotEndTheRest() {
        let samples = [
            MotionSample(start: at(0, 23), kind: .still),
            MotionSample(start: at(1, 7), kind: .unknown),
            MotionSample(start: at(1, 9), kind: .active)
        ]
        let runs = RestRuns.detect(samples, until: at(1, 10))

        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.start, at(0, 23))
        XCTAssertEqual(runs.first?.end, at(1, 9))
    }

    func testShortDaytimeRestIsANap() {
        let samples = [
            MotionSample(start: at(0, 14), kind: .still),
            MotionSample(start: at(0, 14, 50), kind: .active)
        ]
        let runs = RestRuns.detect(samples, until: at(0, 16))

        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first.flatMap { SessionRules.session(from: $0)?.kind }, .nap)
    }

    func testAFortyMinuteDaytimeRestIsNotCalledANap() {
        // Still, yes, but a desk and a nap look the same; motion stays
        // conservative below the nap floor.
        let rest = MotionRest(start: at(0, 10), end: at(0, 10, 40), closed: true)
        XCTAssertNil(SessionRules.session(from: rest))
    }

    func testADozeShorterThanTwentyMinutesIsDropped() {
        let samples = [
            MotionSample(start: at(0, 14), kind: .still),
            MotionSample(start: at(0, 14, 15), kind: .active)
        ]
        XCTAssertTrue(RestRuns.detect(samples, until: at(0, 16)).isEmpty)
    }

    func testEveningRestIsANightAndAnAfternoonRestIsNot() {
        let night = MotionRest(start: at(0, 23), end: at(1, 7), closed: true)
        let nap = MotionRest(start: at(1, 14), end: at(1, 15), closed: true)
        let breakAtWork = MotionRest(start: at(1, 10), end: at(1, 10, 15), closed: true)

        XCTAssertEqual(SessionRules.session(from: night)?.kind, .night)
        XCTAssertEqual(SessionRules.session(from: nap)?.kind, .nap)
        XCTAssertNil(SessionRules.session(from: breakAtWork))
    }

    // MARK: - Merge precedence

    func testMarkedNightBeatsLongerInferredNight() {
        let marked = SleepSession(bedtime: at(0, 23, 30), wake: at(1, 6, 30), source: .manual)
        let inferred = SleepSession(bedtime: at(0, 22), wake: at(1, 7), source: .pickup)
        XCTAssertGreaterThan(inferred.window, marked.window)

        XCTAssertEqual(SleepMerge.merge(marked, inferred).id, marked.id)
        XCTAssertEqual(SleepMerge.merge(inferred, marked).id, marked.id)

        let shorter = SleepSession(bedtime: at(0, 23), wake: at(1, 6), source: .pickup)
        XCTAssertEqual(SleepMerge.merge(shorter, inferred).id, inferred.id)
    }

    /// Sleeps on one day are told apart by their windows, never by the day.
    func testSessionsOnOneDayAreToldApartByTheirWindows() {
        let night = SleepSession(bedtime: at(0, 23), wake: at(1, 7), source: .pickup)
        let nap = SleepSession(bedtime: at(1, 14), wake: at(1, 15), source: .pickup)
        XCTAssertNil(SessionRules.matching(nap, in: [night]))

        let again = SleepSession(bedtime: at(1, 14, 10), wake: at(1, 15, 10), source: .pickup)
        XCTAssertEqual(SessionRules.matching(nap, in: [night, again])?.id, again.id)
    }

    func testAKindFollowsTheWindow() {
        XCTAssertEqual(
            SleepSession(bedtime: at(0, 23), wake: at(1, 7), source: .pickup).kind,
            .night
        )
        XCTAssertEqual(
            SleepSession(bedtime: at(0, 13), wake: at(0, 14), source: .pickup).kind,
            .nap
        )
    }

    // MARK: - Probe scheduling

    private var wakingAtHalfSeven: [SleepSession] {
        (0..<5).map { offset in
            SleepSession(bedtime: at(-offset - 1, 22), wake: at(-offset, 7, 30), source: .pickup)
        }
    }

    func testProbeAimsAtMedianWakeMinusLead() {
        let target = Probe.next(from: at(0, 22), sessions: wakingAtHalfSeven)
        XCTAssertEqual(target, at(1, 7, 10))
    }

    func testProbeRollsPastAStaleTarget() {
        XCTAssertEqual(Probe.next(from: at(0, 7, 25), sessions: wakingAtHalfSeven), at(1, 7, 10))
    }

    func testProbeUsesAnImminentTargetToday() {
        XCTAssertEqual(Probe.next(from: at(0, 7, 0), sessions: wakingAtHalfSeven), at(0, 7, 10))
    }

    func testProbeIgnoresNaps() {
        var sessions = wakingAtHalfSeven
        sessions.insert(
            SleepSession(bedtime: at(0, 14), wake: at(0, 15), source: .pickup),
            at: 0
        )
        XCTAssertEqual(Probe.next(from: at(0, 22), sessions: sessions), at(1, 7, 10))
    }

    func testEarlyProbeIsRetriedSoon() {
        let fired = at(0, 6, 30)
        XCTAssertEqual(Probe.after(fired, recorded: false), fired.addingTimeInterval(45 * 60))
        XCTAssertEqual(Probe.after(fired, recorded: true), fired.addingTimeInterval(6 * 3600))
    }

    // MARK: - Sleep Regularity Index

    func testRegularityIsPerfectForIdenticalDays() {
        let sessions = (0..<6).map { offset in
            SleepSession(bedtime: at(-offset - 1, 22), wake: at(-offset, 6), source: .pickup)
        }
        let sri = Stats.sri(sessions, days: 7)

        XCTAssertNotNil(sri)
        XCTAssertEqual(sri ?? 0, 100, accuracy: 0.001)
    }

    func testRegularityIsNeutralForChanceAgreement() {
        var sessions: [SleepSession] = []
        for offset in 0..<9 {
            let day = -offset
            if offset % 2 == 0 {
                sessions.append(SleepSession(bedtime: at(day - 1, 22), wake: at(day, 6), source: .pickup))
            } else {
                sessions.append(SleepSession(bedtime: at(day, 4), wake: at(day, 12), source: .pickup))
            }
        }
        let sri = Stats.sri(sessions, days: 9)

        XCTAssertNotNil(sri)
        XCTAssertEqual(sri ?? -100, 0, accuracy: 1)
    }

    func testRegularityClampsAtZeroWhenInverted() {
        var sessions: [SleepSession] = []
        for offset in 0..<9 {
            let day = -offset
            if offset % 2 == 0 {
                sessions.append(SleepSession(bedtime: at(day - 1, 22), wake: at(day, 6), source: .pickup))
            } else {
                sessions.append(SleepSession(bedtime: at(day, 6), wake: at(day, 14), source: .pickup))
            }
        }
        XCTAssertEqual(Stats.sri(sessions, days: 9) ?? -100, 0, accuracy: 0.0001)
    }

    // MARK: - Stage shape

    func testStageShapeFromSyntheticStages() {
        let stages = [
            Stage(kind: .awake, start: at(0, 23), end: at(0, 23, 20)),
            Stage(kind: .core, start: at(0, 23, 20), end: at(1, 1)),
            Stage(kind: .deep, start: at(1, 1), end: at(1, 2)),
            Stage(kind: .awake, start: at(1, 2), end: at(1, 2, 10)),
            Stage(kind: .rem, start: at(1, 2, 10), end: at(1, 3, 10)),
            Stage(kind: .awake, start: at(1, 3, 10), end: at(1, 3, 12)),
            Stage(kind: .core, start: at(1, 3, 12), end: at(1, 7))
        ]
        let session = SleepSession(
            bedtime: at(0, 23),
            wake: at(1, 7),
            asleep: 448 * 60,
            source: .health,
            stages: stages
        )
        let shape = NightShape(session)

        XCTAssertNotNil(shape)
        XCTAssertEqual(shape?.onset ?? 0, 20 * 60, accuracy: 0.001)
        XCTAssertEqual(shape?.wakings, 1)
        XCTAssertEqual(shape?.deep ?? 0, 60.0 / 448.0, accuracy: 0.000001)
    }

    // MARK: - Movement inside a night

    func testABathroomTripDoesNotSplitTheNight() {
        let samples = [
            MotionSample(start: at(0, 22), kind: .still),
            MotionSample(start: at(1, 3), kind: .active),
            MotionSample(start: at(1, 3, 20), kind: .still),
            MotionSample(start: at(1, 7), kind: .active)
        ]
        let runs = RestRuns.detect(samples, until: at(1, 8))

        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.start, at(0, 22))
        XCTAssertEqual(runs.first?.end, at(1, 7))
        XCTAssertEqual(runs.first?.awakeTime ?? 0, 20 * 60, accuracy: 1)

        guard let rest = runs.first, let session = SessionRules.session(from: rest) else {
            return XCTFail("the night was not recorded")
        }
        XCTAssertEqual(session.kind, .night)
        XCTAssertEqual(session.window, at(1, 7).timeIntervalSince(at(0, 22)), accuracy: 1)
        XCTAssertEqual(session.asleep, session.window - 20 * 60, accuracy: 1)
        XCTAssertEqual(session.stages.filter { $0.kind == .awake }.count, 1)
    }

    func testMovementLongerThanTheBridgeStillEndsTheNight() {
        let samples = [
            MotionSample(start: at(0, 22), kind: .still),
            MotionSample(start: at(1, 3), kind: .active),
            MotionSample(start: at(1, 5), kind: .still),
            MotionSample(start: at(1, 8), kind: .active)
        ]
        let runs = RestRuns.detect(samples, until: at(1, 9))

        // The long waking ends the night at 03:00. The hours before it are a
        // night of their own and the stillness after it is another, so the two
        // are never joined into one rest.
        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(runs.map(\.end), [at(1, 3), at(1, 8)])
        XCTAssertEqual(runs.first.flatMap { SessionRules.session(from: $0) }?.kind, .night)
        XCTAssertEqual(runs.last.flatMap { SessionRules.session(from: $0) }?.kind, .night)
    }

    func testGettingUpAndLeavingThePhoneEndsTheNight() {
        let samples = [
            MotionSample(start: at(0, 22), kind: .still),
            MotionSample(start: at(1, 7), kind: .active),
            MotionSample(start: at(1, 7, 30), kind: .still),
            MotionSample(start: at(1, 12, 30), kind: .active)
        ]
        let runs = RestRuns.detect(samples, until: at(1, 13))

        // The stillness of an empty room after the morning is not more sleep.
        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(runs.first?.end, at(1, 7))
        XCTAssertEqual(runs.first?.awakeTime, 0)
    }

    func testADaytimeRestIsNotBridgedIntoANap() {
        let samples = [
            MotionSample(start: at(0, 13), kind: .still),
            MotionSample(start: at(0, 13, 30), kind: .active),
            MotionSample(start: at(0, 13, 40), kind: .still),
            MotionSample(start: at(0, 15), kind: .active)
        ]
        let runs = RestRuns.detect(samples, until: at(0, 16))

        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(runs.first?.awakeTime, 0)
    }

    func testMovementOfExactlyTheBridgeIsKept() {
        let samples = [
            MotionSample(start: at(0, 22), kind: .still),
            MotionSample(start: at(1, 3), kind: .active),
            MotionSample(start: at(1, 3).addingTimeInterval(RestRuns.bridge), kind: .still),
            MotionSample(start: at(1, 7), kind: .active)
        ]
        let runs = RestRuns.detect(samples, until: at(1, 8))

        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.start, at(0, 22))
        XCTAssertEqual(runs.first?.end, at(1, 7))
        XCTAssertEqual(runs.first?.awakeTime ?? 0, RestRuns.bridge, accuracy: 1)
    }

    func testMovementPastTheBridgeEndsTheNight() {
        let samples = [
            MotionSample(start: at(0, 22), kind: .still),
            MotionSample(start: at(1, 3), kind: .active),
            MotionSample(start: at(1, 3).addingTimeInterval(RestRuns.bridge + 1), kind: .still),
            MotionSample(start: at(1, 7), kind: .active)
        ]
        let runs = RestRuns.detect(samples, until: at(1, 8))

        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(runs.first?.end, at(1, 3))
    }

    func testTheNightIsBridgedWhenItSettlesExactlyAtSix() {
        let samples = [
            MotionSample(start: at(0, 22), kind: .still),
            MotionSample(start: at(1, 5, 40), kind: .active),
            MotionSample(start: at(1, 6), kind: .still),
            MotionSample(start: at(1, 8), kind: .active)
        ]
        let runs = RestRuns.detect(samples, until: at(1, 9))

        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.end, at(1, 8))
        XCTAssertEqual(runs.first?.awakeTime ?? 0, 20 * 60, accuracy: 1)
    }

    func testTheNightIsNotBridgedWhenItSettlesAfterSix() {
        let samples = [
            MotionSample(start: at(0, 22), kind: .still),
            MotionSample(start: at(1, 5, 40), kind: .active),
            MotionSample(start: at(1, 6).addingTimeInterval(1), kind: .still),
            MotionSample(start: at(1, 8), kind: .active)
        ]
        let runs = RestRuns.detect(samples, until: at(1, 9))

        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(runs.first?.end, at(1, 5, 40))
        XCTAssertEqual(runs.first?.awakeTime, 0)
    }

    func testAnEarlyBedtimeIsStillANight() {
        let rest = MotionRest(start: at(0, 19), end: at(1, 6), closed: true)
        XCTAssertEqual(SessionRules.session(from: rest)?.kind, .night)
    }

    func testARestEndingExactlyAtNineIsANap() {
        let rest = MotionRest(start: at(0, 19, 40), end: at(0, 21), closed: true)
        XCTAssertEqual(SessionRules.session(from: rest)?.kind, .nap)
    }

    func testAGapAcrossMidnightIsStillANight() {
        XCTAssertEqual(SessionRules.gap(from: at(0, 22, 30), to: at(1, 6, 30))?.kind, .night)
        XCTAssertTrue(SessionRules.nightInProgress(from: at(0, 23, 30), to: at(1, 2, 30)))
    }

    func testAnEveningRestAfterNineIsNotANap() {
        let rest = MotionRest(start: at(0, 21, 15), end: at(0, 22, 30), closed: true)
        XCTAssertNil(SessionRules.session(from: rest))
    }

    func testAnAppOpenInTheSmallHoursKeepsTheNightOnset() {
        XCTAssertTrue(SessionRules.nightInProgress(from: at(0, 23), to: at(1, 3)))
        XCTAssertFalse(SessionRules.nightInProgress(from: at(0, 23), to: at(1, 7)))
        XCTAssertFalse(SessionRules.nightInProgress(from: at(0, 14), to: at(0, 15)))
        XCTAssertFalse(SessionRules.nightInProgress(from: at(0, 23), to: at(0, 23, 40)))
    }

    // MARK: - Phone use inside a sleep

    func testTwoPhoneSightingsBecomeOneAwakeStretch() {
        let marks = [AwakeMark(at: at(1, 2)), AwakeMark(at: at(1, 2, 4))]
        let stages = PhoneUse.awake(marks, from: at(0, 22), to: at(1, 7))

        XCTAssertEqual(stages.count, 1)
        XCTAssertEqual(stages.first?.start, at(1, 1, 55))
        XCTAssertEqual(stages.first?.end, at(1, 2, 9))
    }

    func testAPhoneSightingBecomesAwakeTimeInADetectedNight() {
        let night = SleepSession(bedtime: at(0, 22), wake: at(1, 6), source: .pickup)
        let result = PhoneUse.applying([AwakeMark(at: at(1, 2))], to: night)

        XCTAssertEqual(result.asleep, night.window - 10 * 60, accuracy: 1)
        XCTAssertEqual(result.stages.count, 1)
    }

    func testPhoneUseIsNotAppliedToAHealthSession() {
        let health = SleepSession(bedtime: at(0, 22), wake: at(1, 6), source: .health)
        let result = PhoneUse.applying([AwakeMark(at: at(1, 2))], to: health)

        XCTAssertEqual(result.asleep, health.asleep, accuracy: 1)
        XCTAssertTrue(result.stages.isEmpty)
    }

    func testAwakeTimeIsNotCountedTwice() {
        let window = at(1, 6).timeIntervalSince(at(0, 22))
        let night = SleepSession(
            bedtime: at(0, 22),
            wake: at(1, 6),
            asleep: window - 20 * 60,
            source: .pickup,
            stages: [Stage(kind: .awake, start: at(1, 2), end: at(1, 2, 20))]
        )
        let result = PhoneUse.applying([AwakeMark(at: at(1, 2, 10))], to: night)

        XCTAssertEqual(result.stages.count, 1)
        XCTAssertEqual(result.asleep, window - 20 * 60, accuracy: 1)
    }

    func testWakingsAreClampedToTheSession() {
        let night = SleepSession(bedtime: at(0, 22), wake: at(1, 6), source: .pickup)
        let result = PhoneUse.applying(
            [AwakeMark(at: at(0, 21)), AwakeMark(at: at(1, 7)), AwakeMark(at: at(1, 2))],
            to: night
        )

        XCTAssertEqual(result.stages.count, 1)
        let awake = result.stages.reduce(0) { $0 + $1.duration }
        XCTAssertLessThanOrEqual(awake, result.window)
        XCTAssertEqual(result.asleep, result.window - awake, accuracy: 1)
    }

    func testASightingOutsideTheWindowLeavesTheWholeWindowAsleep() {
        let night = SleepSession(bedtime: at(0, 22), wake: at(1, 6), source: .pickup)
        let result = PhoneUse.applying([AwakeMark(at: at(1, 9))], to: night)

        XCTAssertTrue(result.stages.isEmpty)
        XCTAssertEqual(result.asleep, night.window, accuracy: 1)
    }

    func testAHalfHourBeforeTheUsualWakeCountsAsGettingUp() {
        let nights = (0..<5).map { offset in
            SleepSession(bedtime: at(-offset - 1, 22), wake: at(-offset, 7, 30), source: .pickup)
        }

        XCTAssertTrue(WakeWindow.isMorning(at(0, 7), sessions: nights))
        XCTAssertFalse(WakeWindow.isMorning(at(0, 3), sessions: nights))
    }

    // MARK: - Insights

    func testBedtimeDriftIsReported() {
        var sessions: [SleepSession] = []
        for offset in 0..<9 {
            switch offset {
            case 0..<3:
                sessions.append(SleepSession(bedtime: at(-offset, 0), wake: at(-offset, 7), source: .pickup))
            case 3..<6:
                sessions.append(SleepSession(bedtime: at(-offset - 1, 23, 30), wake: at(-offset, 7), source: .pickup))
            default:
                sessions.append(SleepSession(bedtime: at(-offset - 1, 23), wake: at(-offset, 7), source: .pickup))
            }
        }
        let drift = Insights.build(sessions, goalHours: 8, now: at(0, 12)).first { $0.id == "drift" }

        XCTAssertNotNil(drift)
        XCTAssertEqual(drift?.value, "+1.0h")
        XCTAssertEqual(drift?.label, "later")
    }
}
