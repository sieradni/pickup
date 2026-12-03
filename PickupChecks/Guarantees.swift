import Foundation
import XCTest

/// Colours and sizes the design depends on, checked against the real values.
final class PaletteChecks: XCTestCase {
    func testEveryLabelAndIconMeetsContrast() {
        let pairs: [(String, UInt32, UInt32)] = [
            ("text on background", Palette.text, Palette.bg),
            ("text on surface", Palette.text, Palette.surface),
            ("dim on background", Palette.dim, Palette.bg),
            ("dim on surface", Palette.dim, Palette.surface),
            ("faded on background", Palette.faded, Palette.bg),
            ("faded on surface", Palette.faded, Palette.surface),
            ("accent on surface", Palette.accent, Palette.surface),
            ("positive on surface", Palette.positive, Palette.surface),
            ("warning on surface", Palette.warning, Palette.surface),
            ("danger on surface", Palette.danger, Palette.surface),
            ("sleep label on gradient start", Palette.onAccent, Palette.sleepStart),
            ("sleep label on gradient end", Palette.onAccent, Palette.sleepEnd),
            ("wake label on gradient start", Palette.dawnInk, Palette.dawnStart),
            ("wake label on gradient end", Palette.dawnInk, Palette.dawnEnd)
        ]
        for (name, foreground, background) in pairs {
            let ratio = Contrast.ratio(foreground, background)
            XCTAssertGreaterThanOrEqual(
                ratio,
                4.5,
                "\(name) measures \(String(format: "%.2f", ratio)):1"
            )
        }
    }
}

final class LayoutChecks: XCTestCase {
    func testControlsMeetTheMinimumTarget() {
        XCTAssertGreaterThanOrEqual(Layout.minTarget, 44)
        XCTAssertGreaterThanOrEqual(Layout.rowHeight, Layout.minTarget)
    }
}

/// The Health round trip: what the app writes must never come back as Health data.
final class HealthIngestChecks: XCTestCase {
    private let ours = "com.sieradni.pickup"
    private let watch = "com.apple.health"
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

    /// The two samples the app writes for one night.
    private func written(_ start: Date, _ end: Date) -> [HealthSampleFact] {
        [
            HealthSampleFact(start: start, end: end, kind: nil, asleep: false, source: ours),
            HealthSampleFact(start: start, end: end, kind: .unspecified, asleep: true, source: ours)
        ]
    }

    func testOwnWriteDoesNotReturnAsAHealthSession() {
        let mine = written(at(0, 22), at(1, 6))
        XCTAssertTrue(HealthIngest.sessions(from: mine, ours: ours).isEmpty)
    }

    func testDeviceNightStillImports() {
        let device = [
            HealthSampleFact(start: at(0, 23), end: at(1, 3), kind: .core, asleep: true, source: watch),
            HealthSampleFact(start: at(1, 3), end: at(1, 4), kind: .deep, asleep: true, source: watch),
            HealthSampleFact(start: at(1, 4), end: at(1, 7), kind: .rem, asleep: true, source: watch)
        ]
        let sessions = HealthIngest.sessions(from: device, ours: ours)

        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.asleep ?? 0, 8 * 3600, accuracy: 1)
        XCTAssertEqual(sessions.first?.stages.count, 3)
    }

    func testOwnSamplesDoNotBridgeTwoDeviceNights() {
        var facts = written(at(0, 7), at(0, 11))
        facts += [
            HealthSampleFact(start: at(0, 22), end: at(1, 6), kind: .core, asleep: true, source: watch),
            HealthSampleFact(start: at(1, 12), end: at(1, 16), kind: .core, asleep: true, source: watch)
        ]
        let sessions = HealthIngest.sessions(from: facts, ours: ours)

        // Six hours apart on their own; the app's own four-hour sample sits
        // between them and would merge them if it were not dropped first.
        XCTAssertEqual(sessions.count, 2)
    }

    func testColdStartKeepsTheNightFromThePhone() {
        // Cold start: the night on disk came from the phone, and Health holds
        // only the copy the app wrote. Nothing may be relabelled.
        let night = SleepSession(bedtime: at(0, 23), wake: at(1, 7), source: .pickup)
        let imported = HealthIngest.sessions(from: written(at(0, 23), at(1, 7)), ours: ours)

        XCTAssertTrue(imported.isEmpty, "the app's own write came back as Health data")

        // Exactly what the store does with whatever came back.
        let kept = imported.reduce(night) { current, item in
            SleepMerge.merge(
                current,
                SleepSession(
                    bedtime: item.bedtime,
                    wake: item.wake,
                    asleep: item.asleep,
                    source: .health,
                    stages: item.stages
                )
            )
        }
        XCTAssertEqual(kept.source, .pickup)
        XCTAssertEqual(kept.id, night.id)
    }

    /// A nap in Health is imported beside the night, not folded into it.
    func testANapIsImportedAsItsOwnSession() {
        let facts = [
            HealthSampleFact(start: at(0, 22), end: at(1, 6), kind: .core, asleep: true, source: watch),
            HealthSampleFact(start: at(1, 13), end: at(1, 13, 40), kind: .core, asleep: true, source: watch)
        ]
        let imported = HealthIngest.sessions(from: facts, ours: ours)

        XCTAssertEqual(imported.count, 2)
        let kinds = imported.map { item in
            SleepSession(
                bedtime: item.bedtime,
                wake: item.wake,
                asleep: item.asleep,
                source: .health
            ).kind
        }
        XCTAssertEqual(kinds.filter { $0 == .nap }.count, 1)
        XCTAssertEqual(kinds.filter { $0 == .night }.count, 1)
    }
}
