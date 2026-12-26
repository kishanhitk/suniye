import SuniyeAnalytics
import XCTest
@testable import Suniye

/// Dictation through the real capture service, on a fake built-in microphone.
@MainActor
final class MicrophoneFlowTests: XCTestCase {
    func testMicrophoneNoticesWhileEchoCancellationRunsKeepTheDictation() async throws {
        let hardware = FakeMicrophoneHardware()
        let app = try await launch(echoCancellation: true, on: hardware)
        app.stubEngine.transcribeResult = .success("Book the room for Friday.")

        await app.pressShortcut()
        await waitUntil { hardware.watchedDeviceID != nil }
        hardware.notify(.selectedDeviceFormat)
        hardware.notify(.defaultInput)
        await waitUntil { hardware.deliveredBlockCount >= 10 }
        hardware.notify(.selectedDeviceFormat)
        await app.releaseShortcut()

        XCTAssertEqual(app.focusedApp.text, "Book the room for Friday.")
        XCTAssertEqual(hardware.startedBackends, [.voiceProcessingEngine])
    }

    func testEchoCancellationThatCannotStartRecordsWithoutIt() async throws {
        let hardware = FakeMicrophoneHardware()
        hardware.failingBackends = [.voiceProcessingEngine: -10875]
        let app = try await launch(echoCancellation: true, on: hardware)
        app.stubEngine.transcribeResult = .success("Send the slides tonight.")

        await app.pressShortcut()
        await waitUntil { hardware.watchedDeviceID != nil }
        hardware.notify(.selectedDeviceFormat)
        await waitUntil { hardware.deliveredBlockCount >= 10 }
        await app.releaseShortcut()

        XCTAssertEqual(app.focusedApp.text, "Send the slides tonight.")
        XCTAssertEqual(hardware.startedBackends, [.voiceProcessingEngine, .inputOnlyHAL])
        XCTAssertEqual(backendReports(app), ["\(SafeLabel(AudioCaptureBackend.inputOnlyHAL.rawValue)) fallback=true rung=1"])
    }

    func testSilentEchoCancellationAndAFailingInputOnlyUnitFallToTheStandardEngine() async throws {
        let hardware = FakeMicrophoneHardware()
        hardware.silentBackends = [.voiceProcessingEngine]
        hardware.failingBackends = [.inputOnlyHAL: -10875]
        let app = try await launch(echoCancellation: true, on: hardware)
        app.stubEngine.transcribeResult = .success("Move the review to Monday.")

        await app.pressShortcut()
        await waitUntil(timeout: 5) { hardware.deliveredBlockCount >= 10 }
        await app.releaseShortcut()

        XCTAssertEqual(app.focusedApp.text, "Move the review to Monday.")
        XCTAssertEqual(hardware.startedBackends, [.voiceProcessingEngine, .inputOnlyHAL, .standardEngine])
        XCTAssertEqual(backendReports(app), [
            "\(SafeLabel(AudioCaptureBackend.voiceProcessingEngine.rawValue)) fallback=false rung=0",
            "\(SafeLabel(AudioCaptureBackend.standardEngine.rawValue)) fallback=true rung=2",
        ])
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

    func testANewDefaultInputWhileEchoCancellationRunsStopsTheDictation() async throws {
        let hardware = FakeMicrophoneHardware()
        let app = try await launch(echoCancellation: true, on: hardware)
        app.stubEngine.transcribeResult = .success("Never typed.")

        await app.pressShortcut()
        await waitUntil { hardware.deliveredBlockCount >= 10 }
        hardware.microphoneIsDefault = false
        hardware.notify(.defaultInput)

        await waitUntil {
            app.appState.floatingIndicatorState == .error(message: "Microphone changed. Try again.")
        }
        XCTAssertEqual(hardware.startedBackends, [.voiceProcessingEngine])
        XCTAssertEqual(app.focusedApp.text, "")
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

    /// Each `audio_backend_used` event, as "backend fallback=… rung=…".
    private func backendReports(_ app: FlowApp) -> [String] {
        app.analytics.trackedEvents.compactMap { event in
            guard case let .audioBackendUsed(backend, fallbackOccurred, rung, _) = event else { return nil }
            return "\(backend) fallback=\(fallbackOccurred) rung=\(rung)"
        }
    }

    private func launch(echoCancellation: Bool, on hardware: FakeMicrophoneHardware) async throws -> FlowApp {
        var general = GeneralSettings(onboardingProgress: .finished)
        general.echoCancellationEnabled = echoCancellation
        let app = try FlowApp(self, general: general, microphoneHardware: hardware)
        await app.launch()
        return app
    }
}
