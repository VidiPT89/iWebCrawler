import XCTest

/// Follows the main path through the app. The online test opens Wikipedia and looks up real references,
/// so it only runs when asked: set TEST_RUNNER_ONLINE=1 before `xcodebuild test`.
final class ExplorationTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-language", "en", "-appearance", "light", "-reducedMotion", "NO", "-finishedExplorations", "-1000"] + (extra.isEmpty ? ["-followLinks", "NO"] : extra)
        app.launch()
        XCTAssertTrue(app.buttons["explore.toggle"].waitForExistence(timeout: 20))
        // The introduction covers the window for its first seconds.
        expectation(for: NSPredicate(format: "isHittable == true && isEnabled == true"), evaluatedWith: app.buttons["explore.collect"])
        waitForExpectations(timeout: 20)
        return app
    }
    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
    @MainActor
    private func text(_ app: XCUIApplication, _ pattern: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES %@", pattern)).firstMatch
    }

    @MainActor
    func testCollectAllFilterAndExport() {
        let app = launch()
        app.buttons["explore.collect"].tap()
        XCTAssertTrue(text(app, "11 / 11").waitForExistence(timeout: 5), "Collect all did not finish at once")
        keep(app, "collected")
        app.segmentedControls.buttons["Map"].tap(); keep(app, "map")
        app.segmentedControls.buttons["Discoveries"].tap()
        XCTAssertTrue(app.buttons["references.complete"].waitForExistence(timeout: 5))
        app.buttons["export.prepare"].tap()
        for format in ["json", "csv", "bib", "ris"] { XCTAssertTrue(app.buttons["export.\(format)"].waitForExistence(timeout: 5), format) }
        keep(app, "export")
        app.buttons["DOI"].tap()
        XCTAssertTrue(app.buttons["Export selection (1)"].waitForExistence(timeout: 5), "A filter must narrow the export")
    }

    @MainActor
    func testReopenedExplorationContinues() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONLINE"] == "1", "Needs the internet")
        var app = launch(["-followLinks", "YES"])
        let field = app.textFields["address.input"]
        field.tap(); field.press(forDuration: 1.2)
        if app.menuItems["Select All"].waitForExistence(timeout: 3) { app.menuItems["Select All"].tap() }
        field.typeText("en.wikipedia.org/wiki/Orb-weaver_spider\n")
        let ready = NSPredicate(format: "isEnabled == true")
        sleep(3)
        expectation(for: ready, evaluatedWith: app.buttons["explore.collect"]); waitForExpectations(timeout: 40)
        app.buttons["explore.collect"].tap()
        XCTAssertTrue(text(app, "Exploration complete").waitForExistence(timeout: 90)); keep(app, "followed")
        XCTAssertTrue(text(app, "5, pages").exists, "Five pages expected")
        app.segmentedControls.buttons["Map"].tap(); sleep(1); keep(app, "big-map")
        app.segmentedControls.buttons["Discoveries"].tap()
        app.buttons["references.complete"].tap(); sleep(2); keep(app, "looking-up")
        XCTAssertTrue(text(app, "Details found for .*").waitForExistence(timeout: 180)); keep(app, "completed")
        app.buttons["DOI"].firstMatch.tap(); sleep(1); keep(app, "doi")
        app.scrollViews.buttons.matching(NSPredicate(format: "label BEGINSWITH 'DOI,'")).firstMatch.tap()
        sleep(2); keep(app, "detail")

        app.terminate()
        app = launch(["-followLinks", "YES"])
        app.buttons["history.open"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'en.wikipedia.org'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); keep(app, "history"); row.tap()
        sleep(2)
        expectation(for: ready, evaluatedWith: app.buttons["explore.collect"]); waitForExpectations(timeout: 40)
        app.buttons["explore.collect"].tap()
        XCTAssertTrue(text(app, "9, pages").waitForExistence(timeout: 90), "The reopened exploration did not go on to new pages")
        keep(app, "continued")
    }
}
