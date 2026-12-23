import XCTest

/// Walks through every screen and keeps a picture of each, so a change to the
/// interface can be looked at before it ships. A control that cannot be reached
/// fails the run.
@MainActor
final class Tour: XCTestCase {
    private var app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = true
    }

    func testFirstLaunch() {
        open("first")
        shoot("01 Now, first launch")
        tab("Trends")
        shoot("02 Trends, empty")
        tab("Log")
        shoot("03 Log, empty")
    }

    func testOpenedLate() {
        open("late")
        let accept = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Accept this and'")).firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 10), "the nights slept while the app was closed were not found")
        shoot("04 Now, opened late")
        accept.tap()
        XCTAssertTrue(app.buttons["Yes, add it"].waitForExistence(timeout: 5))
        shoot("05 Now, daytime question")
        press("Yes, add it")
        app.swipeUp()
        shoot("06 Now, lower half")

        tab("Trends")
        shoot("07 Trends")
        app.swipeUp()
        shoot("08 Trends, lower half")

        tab("Log")
        shoot("09 Log")
        let night = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Night,'")).firstMatch
        XCTAssertTrue(night.waitForExistence(timeout: 5))
        night.tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 5))
        shoot("10 Editor")
        press("Cancel")
        press("Add a session")
        press("Nap")
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 5))
        shoot("11 New nap")
        press("Woke up 15 minutes earlier")
        press("Cancel")

        tab("Now")
        app.swipeDown()
        press("Settings")
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        shoot("12 Settings")
        press("Done")
        press("Going to sleep")
        XCTAssertTrue(app.staticTexts["Good night. Under 20 minutes nothing is recorded."].waitForExistence(timeout: 5))
        shoot("13 Now, asleep")
    }

    func testLargeType() {
        open("late", type: "UICTContentSizeCategoryAccessibilityXL")
        shoot("14 Now, large type")
        app.swipeUp()
        shoot("15 Now, large type, lower half")
        tab("Trends")
        shoot("16 Trends, large type")
        tab("Log")
        shoot("17 Log, large type")
        let night = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Night,'")).firstMatch
        XCTAssertTrue(night.waitForExistence(timeout: 5))
        night.tap()
        shoot("18 Editor, large type")
        app.swipeUp()
        shoot("19 Editor, large type, lower half")
        press("Cancel")
        tab("Now")
        app.swipeDown()
        app.swipeDown()
        press("Settings")
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        app.swipeUp()
        shoot("20 Settings, large type")
    }

    // MARK: - Steps

    /// Opens the app on made-up sleep, in a time zone where it is now the early
    /// afternoon, so the pictures do not depend on when the run started.
    private func open(_ demo: String, type: String? = nil) {
        app = XCUIApplication()
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let ahead = 14 - utc.component(.hour, from: Date())
        // These names count the other way: Etc/GMT-3 is three hours ahead.
        app.launchEnvironment["TZ"] = ahead == 0 ? "Etc/GMT" : "Etc/GMT\(ahead > 0 ? "-" : "+")\(abs(ahead))"
        app.launchArguments = ["-demo", demo]
        if let type { app.launchArguments += ["-UIPreferredContentSizeCategoryName", type] }
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Now"].waitForExistence(timeout: 30))
    }

    private func tab(_ name: String) {
        app.tabBars.buttons[name].tap()
    }

    private func press(_ name: String) {
        let button = app.buttons[name].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no button named \(name)")
        if button.exists { button.tap() }
    }

    private func shoot(_ name: String) {
        // Long enough for a sheet or a tab to finish moving.
        Thread.sleep(forTimeInterval: 1)
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }
}
