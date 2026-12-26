import XCTest

/// Adds Bench Keyboard in Settings and turns on Full Access for it.
final class EnableKeyboardTests: XCTestCase {
    private let benchKeyboard = "dev.suniye.coremlbench.keyboard"

    func testEnableBenchKeyboard() {
        continueAfterFailure = false
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.terminate()
        settings.activate()
        for _ in 0..<4 {
            settings.swipeDown()
        }
        tap("General", in: settings)
        tap("Keyboard", in: settings)
        tap("Keyboards", in: settings)
        if !row(benchKeyboard, in: settings).exists {
            tap("Add New Keyboard", in: settings)
            tap("Core ML Bench", in: settings)
        }
        tap(benchKeyboard, in: settings)
        let fullAccess = settings.switches["Allow Full Access"]
        XCTAssertTrue(fullAccess.waitForExistence(timeout: 10))
        if fullAccess.value as? String != "1" {
            fullAccess.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            let allow = settings.alerts.buttons["Allow"]
            XCTAssertTrue(allow.waitForExistence(timeout: 10))
            allow.tap()
        }
        XCTAssertEqual(fullAccess.value as? String, "1")
    }

    private func row(_ label: String, in app: XCUIApplication) -> XCUIElement {
        let match = NSPredicate(format: "label == %@ OR label BEGINSWITH %@ OR identifier == %@", label, label + ", ", label)
        return app.buttons.matching(match).firstMatch.exists ? app.buttons.matching(match).firstMatch : app.staticTexts.matching(match).firstMatch
    }

    private func tap(_ label: String, in app: XCUIApplication) {
        _ = row(label, in: app).waitForExistence(timeout: 3)
        for _ in 0..<10 {
            let element = row(label, in: app)
            if element.exists && element.isHittable {
                element.tap()
                return
            }
            app.swipeUp()
        }
        XCTFail("\(label) not found:\n\(app.debugDescription)")
    }
}
