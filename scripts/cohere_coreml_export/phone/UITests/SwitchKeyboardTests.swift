import XCTest

/// Launches the harness in keyboard mode with the tag in BENCH_TAG (pass it to xcodebuild as
/// TEST_RUNNER_BENCH_TAG) and switches its text field to Bench Keyboard with the globe key menu.
final class SwitchKeyboardTests: XCTestCase {
    func testSwitchToBenchKeyboard() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "dev.suniye.coremlbench")
        app.launchArguments = [ProcessInfo.processInfo.environment["BENCH_TAG"] ?? "kb", "keyboard"]
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let globe = [app, springboard].lazy
            .map { $0.buttons.matching(NSPredicate(format: "label == 'Next keyboard' OR identifier == 'Next keyboard'")).firstMatch }
            .first { $0.waitForExistence(timeout: 5) }
        guard let globe else {
            return XCTFail("no globe key:\n\(app.debugDescription)")
        }
        globe.press(forDuration: 1.2)
        let choice = NSPredicate(format: "label BEGINSWITH 'Bench Keyboard'")
        for root in [app, springboard] {
            let item = root.descendants(matching: .any).matching(choice).firstMatch
            if item.waitForExistence(timeout: 3) {
                item.tap()
                sleep(UInt32(ProcessInfo.processInfo.environment["BENCH_HOLD_SECONDS"] ?? "0") ?? 0)
                return
            }
        }
        XCTFail("no Bench Keyboard item:\n\(app.debugDescription)\n\(springboard.debugDescription)")
    }
}
