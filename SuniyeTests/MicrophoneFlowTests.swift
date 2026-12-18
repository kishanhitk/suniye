import XCTest
@testable import Suniye

/// Dictation through the real capture service, on a fake built-in microphone.
@MainActor
final class MicrophoneFlowTests: XCTestCase {
    func testMicrophoneLayoutNoticesWhileEchoCancellationRunsKeepTheDictation() async throws {
        let hardware = FakeMicrophoneHardware()
        let app = try await launch(echoCancellation: true, on: hardware)
        app.stubEngine.transcribeResult = .success("Book the room for Friday.")

        await app.pressShortcut()
        await waitUntil { hardware.watchedDeviceID != nil }
        hardware.notify(.selectedDeviceFormat)
        await waitUntil { hardware.deliveredBlockCount >= 10 }
        hardware.notify(.selectedDeviceFormat)
        await app.releaseShortcut()

        XCTAssertEqual(app.focusedApp.text, "Book the room for Friday.")
        XCTAssertEqual(hardware.startedBackends, [.voiceProcessingEngine])
    }

    func testEchoCancellationWithAMicrophoneThatIsNotTheDefaultRecordsWithoutIt() async throws {
        let hardware = FakeMicrophoneHardware()
        hardware.microphoneIsDefault = false
        let app = try await launch(echoCancellation: true, on: hardware)
        app.stubEngine.transcribeResult = .success("Lunch is at noon.")

        XCTAssertEqual(app.appState.microphone.audioRouteWarningText, "Echo cancellation is unavailable for the current audio route.")
        await app.pressShortcut()
        await waitUntil { hardware.deliveredBlockCount >= 10 }
        await app.releaseShortcut()

        XCTAssertEqual(app.focusedApp.text, "Lunch is at noon.")
        XCTAssertEqual(hardware.startedBackends, [.inputOnlyHAL])
    }

    func testAMicrophoneRateChangeBeforeTheFirstFrameRecordsAtTheNewRate() async throws {
        let hardware = FakeMicrophoneHardware()
        hardware.silentBackends = [.inputOnlyHAL]
        let app = try await launch(echoCancellation: false, on: hardware)
        app.stubEngine.transcribeResult = .success("Call me after lunch.")

        await app.pressShortcut()
        await waitUntil { hardware.watchedDeviceID != nil }
        hardware.silentBackends = []
        hardware.sampleRate = 44_100
        hardware.notify(.selectedDeviceFormat)
        await waitUntil { hardware.deliveredBlockCount >= 10 }
        hardware.notify(.selectedDeviceFormat)
        await app.releaseShortcut()

        XCTAssertEqual(app.focusedApp.text, "Call me after lunch.")
        XCTAssertEqual(hardware.startedBackends, [.inputOnlyHAL, .inputOnlyHAL])
        XCTAssertEqual(app.stubEngine.decodedSampleRates.last, 44_100)
    }

    func testAMicrophoneRateChangeAfterTheAudioStartedStopsTheDictation() async throws {
        let hardware = FakeMicrophoneHardware()
        let app = try await launch(echoCancellation: false, on: hardware)
        app.stubEngine.transcribeResult = .success("Never typed.")

        await app.pressShortcut()
        await waitUntil { hardware.deliveredBlockCount >= 10 }
        hardware.sampleRate = 44_100
        hardware.notify(.selectedDeviceFormat)

        await waitUntil {
            app.appState.floatingIndicatorState == .error(message: "The microphone format changed. Try again.")
        }
        XCTAssertEqual(hardware.startedBackends, [.inputOnlyHAL, .inputOnlyHAL])
        XCTAssertFalse(app.stubEngine.decodes.contains(.final), "48 kHz and 44.1 kHz audio never reach the engine as one clip")
        XCTAssertEqual(app.focusedApp.text, "")
    }

    func testAMicrophoneWhoseRateKeepsChangingStopsTheDictation() async throws {
        let hardware = FakeMicrophoneHardware()
        hardware.silentBackends = [.inputOnlyHAL]
        let app = try await launch(echoCancellation: false, on: hardware)

        await app.pressShortcut()
        await waitUntil { hardware.watchedDeviceID != nil }
        for (index, rate) in [44_100, 48_000].enumerated() {
            hardware.sampleRate = rate
            hardware.notify(.selectedDeviceFormat)
            await waitUntil { hardware.startedBackends.count == index + 2 }
        }
        hardware.sampleRate = 44_100
        hardware.notify(.selectedDeviceFormat)

        await waitUntil {
            app.appState.floatingIndicatorState == .error(message: "The microphone format changed. Try again.")
        }
        XCTAssertEqual(hardware.startedBackends, [.inputOnlyHAL, .inputOnlyHAL, .inputOnlyHAL])
        XCTAssertEqual(app.focusedApp.text, "")
    }

    private func launch(echoCancellation: Bool, on hardware: FakeMicrophoneHardware) async throws -> FlowApp {
        var general = GeneralSettings(onboardingProgress: .finished)
        general.echoCancellationEnabled = echoCancellation
        let app = try FlowApp(self, general: general, microphoneHardware: hardware)
        await app.launch()
        return app
    }
}
