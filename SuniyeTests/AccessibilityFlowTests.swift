import XCTest
@testable import Suniye

/// Accessibility that stays off after the user allowed it: System Settings keeps
/// an entry that macOS ignores. The app offers Reset access, then the manual steps.
@MainActor
final class AccessibilityFlowTests: XCTestCase {
    func testResetIsOfferedOnlyAfterATryFailsWithoutAPastGrant() async throws {
        let app = try FlowApp(self)
        app.accessibilityTrusted = false
        await app.launch()
        XCTAssertEqual(app.appState.accessibilityAction, .allow)

        app.appState.applicationDidBecomeActive()
        await app.appState.refreshPermissions()
        XCTAssertEqual(app.appState.accessibilityAction, .allow, "coming back without an ask is not a failed try")
        XCTAssertNil(app.appState.accessibilityRecoveryHint)

        app.appState.requestAccessibilityAccess(.allow, askSurface: .settings)
        await app.appState.refreshPermissions()
        XCTAssertEqual(app.appState.accessibilityAction, .allow, "a refresh while the try runs does not judge it")

        app.appState.applicationDidBecomeActive()

        XCTAssertEqual(app.appState.accessibilityAction, .reset)
        let hint = try XCTUnwrap(app.appState.accessibilityRecoveryHint)
        XCTAssertEqual(SettingsRowID.accessibilityPermission.currentInfo(in: app.appState), hint)
        let tile = try XCTUnwrap(app.appState.attentionItems.first { $0.id == "accessibility-permission-missing" })
        XCTAssertEqual(tile.detail, hint)
        XCTAssertEqual(tile.fixTitle, "Reset access")

        app.appState.requestAccessibilityAccess(.allow, askSurface: .onboarding)
        await drainScheduledTasks()
        XCTAssertTrue(app.accessibilityResetBundleIDs.isEmpty, "a press on the old Allow Access button does not reset")
        XCTAssertEqual(app.appState.accessibilityAction, .reset)
    }

    func testSuccessfulResetAfterAPastGrantAsksAgain() async throws {
        var general = GeneralSettings(onboardingProgress: .finished)
        general.lastKnownAccessibilityGranted = true
        general.accessibilityDragHelperEnabled = false
        let app = try FlowApp(self, general: general)
        app.accessibilityTrusted = false
        await app.launch()
        XCTAssertEqual(app.appState.accessibilityAction, .reset, "a past grant is evidence before any try")

        let tile = try XCTUnwrap(app.appState.attentionItems.first { $0.id == "accessibility-permission-missing" })
        app.appState.handleAttentionFixAction(try XCTUnwrap(tile.fixAction))
        await waitUntil { app.appState.accessibilityAction == .allow }

        XCTAssertEqual(app.accessibilityResetBundleIDs, [try XCTUnwrap(Bundle.main.bundleIdentifier)])
        XCTAssertEqual(app.appState.accessibilityRecovery.attempt, .pending, "the reset starts a new ask")
        XCTAssertTrue(try XCTUnwrap(app.openedURLs.last).absoluteString.contains("Privacy_Accessibility"))

        app.accessibilityTrusted = true
        app.appState.applicationDidBecomeActive()

        XCTAssertEqual(app.appState.accessibilityAction, .none)
        XCTAssertEqual(app.appState.accessibilityRecovery, AccessibilityRecovery())
        XCTAssertTrue(GeneralSettingsStore(userDefaults: app.defaults).load().lastKnownAccessibilityGranted)
    }

    func testAFailedResetLeavesTheManualStepsUntilAccessWorks() async throws {
        let app = try FlowApp(self)
        app.accessibilityTrusted = false
        app.accessibilityResetResult = AccessibilityEntryResetResult(
            status: 64,
            output: "tccutil: No such bundle identifier"
        )
        await app.launch()
        app.appState.requestAccessibilityAccess(.allow, askSurface: .onboarding)
        app.appState.applicationDidBecomeActive()
        XCTAssertEqual(app.appState.accessibilityAction, .reset)

        app.appState.requestAccessibilityAccess(.reset, askSurface: .onboarding)
        await waitUntil { app.appState.accessibilityAction == .manual }

        XCTAssertEqual(app.accessibilityResetBundleIDs.count, 1)
        XCTAssertTrue(try XCTUnwrap(app.openedURLs.last).absoluteString.contains("Privacy_Accessibility"))
        XCTAssertTrue(try XCTUnwrap(app.appState.accessibilityRecoveryHint).contains("add it again with +"))

        let openedBefore = app.openedURLs.count
        app.appState.requestAccessibilityAccess(.manual, askSurface: .onboarding)
        app.appState.openAccessibilitySettingsForGrant()

        XCTAssertEqual(app.appState.accessibilityAction, .manual, "opening System Settings keeps the steps on screen")
        XCTAssertEqual(app.openedURLs.count, openedBefore + 2)
        XCTAssertEqual(app.accessibilityResetBundleIDs.count, 1, "a reset that did not help is not run again")

        app.accessibilityTrusted = true
        app.appState.applicationDidBecomeActive()
        XCTAssertEqual(app.appState.accessibilityAction, .none)
    }
}
