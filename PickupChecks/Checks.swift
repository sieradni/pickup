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

    func testShortRestIsNotANight() {
        let samples = [
            MotionSample(start: at(0, 14), kind: .still),
            MotionSample(start: at(0, 14, 30), kind: .unknown),
            MotionSample(start: at(0, 15), kind: .active)
        ]
        XCTAssertTrue(RestRuns.detect(samples, until: at(0, 16)).isEmpty)
    }

    // MARK: - Merge precedence

    func testMarkedNightBeatsLongerInferredNight() {
        let marked = SleepNight(bedtime: at(0, 23, 30), wake: at(1, 6, 30), source: .manual)
        let inferred = SleepNight(bedtime: at(0, 22), wake: at(1, 7), source: .pickup)
        XCTAssertGreaterThan(inferred.window, marked.window)

        XCTAssertEqual(SleepMerge.merge(marked, inferred).id, marked.id)
        XCTAssertEqual(SleepMerge.merge(inferred, marked).id, marked.id)

        let shorter = SleepNight(bedtime: at(0, 23), wake: at(1, 6), source: .pickup)
        XCTAssertEqual(SleepMerge.merge(shorter, inferred).id, inferred.id)
    }

    // MARK: - Probe scheduling

    private var wakingAtHalfSeven: [SleepNight] {
        (0..<5).map { offset in
            SleepNight(bedtime: at(-offset - 1, 22), wake: at(-offset, 7, 30), source: .pickup)
        }
    }

    func testProbeAimsAtMedianWakeMinusLead() {
        let target = Probe.next(from: at(0, 22), nights: wakingAtHalfSeven)
        XCTAssertEqual(target, at(1, 7, 10))
    }

    func testProbeRollsPastAStaleTarget() {
        XCTAssertEqual(Probe.next(from: at(0, 7, 25), nights: wakingAtHalfSeven), at(1, 7, 10))
    }

    func testProbeUsesAnImminentTargetToday() {
        XCTAssertEqual(Probe.next(from: at(0, 7, 0), nights: wakingAtHalfSeven), at(0, 7, 10))
    }

    func testEarlyProbeIsRetriedSoon() {
        let fired = at(0, 6, 30)
        XCTAssertEqual(Probe.after(fired, recorded: false), fired.addingTimeInterval(45 * 60))
        XCTAssertEqual(Probe.after(fired, recorded: true), fired.addingTimeInterval(6 * 3600))
    }

    // MARK: - Sleep Regularity Index

    func testRegularityIsPerfectForIdenticalDays() {
        let nights = (0..<6).map { offset in
            SleepNight(bedtime: at(-offset - 1, 22), wake: at(-offset, 6), source: .pickup)
        }
        let sri = Stats.sri(nights, days: 7)

        XCTAssertNotNil(sri)
        XCTAssertEqual(sri ?? 0, 100, accuracy: 0.001)
    }

    func testRegularityIsNeutralForChanceAgreement() {
        var nights: [SleepNight] = []
        for offset in 0..<9 {
            let day = -offset
            if offset % 2 == 0 {
                nights.append(SleepNight(bedtime: at(day - 1, 22), wake: at(day, 6), source: .pickup))
            } else {
                nights.append(SleepNight(bedtime: at(day, 4), wake: at(day, 12), source: .pickup))
            }
        }
        let sri = Stats.sri(nights, days: 9)

        XCTAssertNotNil(sri)
        XCTAssertEqual(sri ?? -100, 0, accuracy: 1)
    }

    func testRegularityClampsAtZeroWhenInverted() {
        var nights: [SleepNight] = []
        for offset in 0..<9 {
            let day = -offset
            if offset % 2 == 0 {
                nights.append(SleepNight(bedtime: at(day - 1, 22), wake: at(day, 6), source: .pickup))
            } else {
                nights.append(SleepNight(bedtime: at(day, 6), wake: at(day, 14), source: .pickup))
            }
        }
        XCTAssertEqual(Stats.sri(nights, days: 9) ?? -100, 0, accuracy: 0.0001)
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
        let night = SleepNight(
            bedtime: at(0, 23),
            wake: at(1, 7),
            asleep: 448 * 60,
            source: .health,
            stages: stages
        )
        let shape = NightShape(night)

        XCTAssertNotNil(shape)
        XCTAssertEqual(shape?.onset ?? 0, 20 * 60, accuracy: 0.001)
        XCTAssertEqual(shape?.wakings, 1)
        XCTAssertEqual(shape?.deep ?? 0, 60.0 / 448.0, accuracy: 0.000001)
    }

    // MARK: - Insights

    func testBedtimeDriftIsReported() {
        var nights: [SleepNight] = []
        for offset in 0..<9 {
            switch offset {
            case 0..<3:
                nights.append(SleepNight(bedtime: at(-offset, 0), wake: at(-offset, 7), source: .pickup))
            case 3..<6:
                nights.append(SleepNight(bedtime: at(-offset - 1, 23, 30), wake: at(-offset, 7), source: .pickup))
            default:
                nights.append(SleepNight(bedtime: at(-offset - 1, 23), wake: at(-offset, 7), source: .pickup))
            }
        }
        let drift = Insights.build(nights, goalHours: 8).first { $0.id == "drift" }

        XCTAssertNotNil(drift)
        XCTAssertEqual(drift?.value, "+1.0h")
        XCTAssertEqual(drift?.label, "later")
    }
}
