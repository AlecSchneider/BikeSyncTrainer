import XCTest

@MainActor
final class BikeSyncFlowTests: XCTestCase {
    private func capture(_ title: String) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = title
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func create(_ name: String, in app: XCUIApplication) {
        let add = app.buttons["Add rider"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        if !add.isHittable { app.swipeUp() }
        add.tap()
        let input = app.textFields["Name"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText(name)
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["choose-\(name)"].waitForExistence(timeout: 5))
    }

    func testPracticeRideAndProfileSwitching() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let name = "Alex " + String(UUID().uuidString.prefix(4))
        let other = "Sam " + String(UUID().uuidString.prefix(4))
        create(name, in: app)
        create(other, in: app)
        let rider = app.buttons["choose-\(name)"]
        capture("Rider selection")
        rider.tap()
        let practice = app.buttons["Practice ride"]
        XCTAssertTrue(practice.waitForExistence(timeout: 5))
        capture("Equipment overview")
        let rotate = app.frame.width >= 740
        defer { if rotate { XCUIDevice.shared.orientation = .portrait } }
        if rotate {
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertGreaterThan(app.frame.width, app.frame.height)
            // XCUIApplication reports the new frame before UIKit finishes rotating.
            RunLoop.current.run(until: Date().addingTimeInterval(0.7))
            capture("Landscape setup")
        }
        for _ in 0..<3 where !practice.isHittable { app.swipeUp() }
        practice.tap()
        let lock = app.buttons["Lock resistance"]
        XCTAssertTrue(lock.waitForExistence(timeout: 5))
        lock.tap()
        let increase = app.buttons["Increase resistance"]
        for _ in 0..<5 { increase.tap() }
        let value = app.staticTexts["resistanceValue"]
        XCTAssertEqual(value.label, "55")
        capture("Locked at 55")
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '35'"), object: value)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 20), .completed)
        capture("Followed next target to 35")
        app.buttons["Unlock resistance"].tap()
        app.buttons["End ride"].firstMatch.tap()
        app.buttons["End session"].tap()
        let change = app.buttons["Switch rider"]
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        if !change.isHittable { app.swipeDown() }
        change.tap()
        XCTAssertTrue(rider.waitForExistence(timeout: 5))
        app.buttons["choose-\(other)"].tap()
        XCTAssertTrue(app.staticTexts["Riding as \(other)"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(rider.waitForExistence(timeout: 10))
        for profile in [name, other] {
            app.buttons["Edit \(profile)"].tap()
            app.buttons["Delete rider"].firstMatch.tap()
            app.buttons["Delete profile"].tap()
            XCTAssertTrue(app.buttons["choose-\(profile)"].waitForNonExistence(timeout: 5))
        }
    }
}
