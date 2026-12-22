import SuniyeAnalytics
import SwiftUI
import XCTest
@testable import Suniye

/// Dictation from the shortcut to the text in the focused field.
@MainActor
final class DictationFlowTests: XCTestCase {
    func testSpeechIsRecognizedOnTheMacAndTypedIntoTheField() async throws {
        let app = try FlowApp(self, speech: .parakeet)
        await app.launch()
        let speech = try await SpokenAudio.sentence("Please schedule the dentist appointment for Tuesday.")

        await app.dictate(speech)

        let typed = app.focusedApp.text
        XCTAssertTrue(typed.lowercased().contains("dentist appointment"), "typed: \(typed)")
        XCTAssertTrue(typed.lowercased().contains("tuesday"), "the last word is kept; typed: \(typed)")
        XCTAssertEqual(app.appState.recentResults.map(\.text), [typed])
        XCTAssertGreaterThan(app.appState.library.stats.lifetimeWords, 0)
    }

    func testTheSpeechEngineGetsTheUserWordsThenTheNewestLearnedWords() async throws {
        let learned = (1 ... LLMSettings.maxTranscriptionTerms).map { "Learned\($0)" }
        let app = try FlowApp(self, llm: LLMSettings(autoLearnedKeywordsRaw: learned.joined(separator: "\n")))
        await app.launch()
        await waitUntil { app.stubEngine.vocabulary == Array(learned.reversed()) }

        app.appState.addVocabularyTerm("Suniye")

        await waitUntil { app.stubEngine.vocabulary.first == "Suniye" }
        XCTAssertEqual(app.stubEngine.vocabulary, ["Suniye"] + learned.reversed().dropLast())
        XCTAssertEqual(LLMDefaults.parseKeywords(from: app.appState.llmAutoLearnedKeywordsRaw), learned, "the stored list keeps every learned word")

        let pasted = Array(repeating: "A pasted paragraph is not a word.", count: 4).joined(separator: " ")
        let accented = "a" + String(repeating: "\u{301}", count: 200)
        app.appState.addVocabularyTerm(pasted)
        app.appState.addVocabularyTerm(accented)
        app.appState.addVocabularyTerm("Kishan")

        await waitUntil { app.stubEngine.vocabulary.first == "Suniye" && app.stubEngine.vocabulary.dropFirst().first == "Kishan" }
        XCTAssertFalse(app.stubEngine.vocabulary.contains(pasted), "an entry too long for a term does not reach the engine")
        XCTAssertFalse(app.stubEngine.vocabulary.contains(accented), "the length counts what the tokenizer reads, not the visible characters")
        XCTAssertTrue(LLMDefaults.parseKeywords(from: app.appState.llmKeywordsRaw).contains(pasted), "the entry stays in the list")
    }

    func testNoiseWithoutSpeechIsNeitherTypedNorSaved() async throws {
        let app = try FlowApp(self, speech: .parakeet)
        await app.launch()

        await app.dictate(RoomNoise.make(seconds: 2))

        XCTAssertEqual(app.focusedApp.text, "")
        XCTAssertTrue(app.appState.recentResults.isEmpty)
        let stoppedBySpeechCheck = app.analytics.trackedEvents.contains {
            if case .dictationEmpty(reason: .noSpeech) = $0 { return true }
            return false
        }
        XCTAssertTrue(stoppedBySpeechCheck, "the speech check stops the clip before the engine")
    }

    func testAControlThatIsNotTextKeepsTheClipboardAndPasteLastTypesTheText() async throws {
        let app = try FlowApp(self)
        await app.launch()
        app.focusedApp.setClipboard("what the user copied")
        app.focusedApp.focus = .notText

        await app.dictate(saying: "Hello from the train.")

        XCTAssertEqual(app.focusedApp.text, "")
        XCTAssertEqual(app.focusedApp.clipboard, "what the user copied")
        XCTAssertEqual(app.appState.recentResults.map(\.text), ["Hello from the train."])
        XCTAssertEqual(app.appState.floatingIndicatorState, .error(message: "Couldn't insert text. Focus a text field, then press ⌃⌘V."))

        app.focusedApp.focus = .textField
        app.hotkeys.onPasteLastTranscript?()
        await waitUntil { app.focusedApp.text == "Hello from the train." }

        XCTAssertEqual(app.focusedApp.returnCount, 0)
        XCTAssertEqual(app.appState.recentResults.count, 1)
    }

    func testAutoSubmitPressesReturnOnlyWhenATextFieldTookTheText() async throws {
        var general = GeneralSettings(onboardingProgress: .finished)
        general.autoSubmitEnabled = true
        let app = try FlowApp(self, general: general)
        await app.launch()
        app.focusedApp.setClipboard("what the user copied")

        await app.dictate(saying: "Ship it.")

        XCTAssertEqual(app.focusedApp.text, "Ship it.")
        XCTAssertEqual(app.focusedApp.returnCount, 1)

        app.focusedApp.focus = .coldBrowser
        await app.dictate(saying: "Ship it again.")
        await waitUntil { app.focusedApp.clipboard == "what the user copied" }

        XCTAssertEqual(app.focusedApp.blindPastes, ["Ship it again."])
        XCTAssertEqual(app.focusedApp.returnCount, 1, "Return is withheld when no field can be seen")
    }

    func testABrowserPasteIsHiddenFromClipboardHistoryAndTheCopyComesBack() async throws {
        let app = try FlowApp(self)
        await app.launch()
        app.focusedApp.setClipboard("what the user copied")
        app.focusedApp.focus = .coldBrowser

        await app.dictate(saying: "Hello browser.")
        await waitUntil { app.focusedApp.clipboard == "what the user copied" }

        XCTAssertEqual(app.focusedApp.blindPastes, ["Hello browser."])
        let typesAtPaste = try XCTUnwrap(app.focusedApp.pastedClipboardTypes.last)
        XCTAssertTrue(Set(TranscriptClipboard.markerTypes).isSubset(of: typesAtPaste), "types: \(typesAtPaste)")
    }

    func testABrowserThatReadsThePasteLateStillGetsTheTranscript() async throws {
        let app = try FlowApp(self)
        await app.launch()
        app.focusedApp.setClipboard("what the user copied")
        app.focusedApp.focus = .coldBrowser
        app.focusedApp.readsPasteLater = true

        await app.dictate(saying: "Sent while busy.")
        try await Task.sleep(for: .milliseconds(600))
        app.focusedApp.readQueuedPastes()
        await waitUntil { app.focusedApp.clipboard == "what the user copied" }

        XCTAssertEqual(app.focusedApp.blindPastes, ["Sent while busy."])
    }

    func testACopyMadeBeforeTheRestoreIsKept() async throws {
        let app = try FlowApp(self)
        await app.launch()
        app.focusedApp.insertionService.transcriptClipboard.timing.timeout = .seconds(1)
        app.focusedApp.setClipboard("what the user copied")
        app.focusedApp.focus = .coldBrowser
        app.focusedApp.readsPasteLater = true

        await app.dictate(saying: "Never read.")
        XCTAssertTrue(
            Set(TranscriptClipboard.markerTypes).isSubset(of: app.focusedApp.clipboardTypes),
            "the transcript is still on the clipboard"
        )
        app.focusedApp.setClipboard("copied while the paste was waiting")
        try await Task.sleep(for: .milliseconds(1500))

        XCTAssertEqual(app.focusedApp.clipboard, "copied while the paste was waiting")
    }

    func testBackToBackPastesRestoreTheCopyFromBeforeTheFirst() async throws {
        let app = try FlowApp(self)
        await app.launch()
        let clipboard = app.focusedApp.insertionService.transcriptClipboard
        clipboard.timing.quietPeriod = .seconds(30)
        app.focusedApp.setClipboard("what the user copied")
        app.focusedApp.focus = .coldBrowser

        await app.dictate(saying: "First one.")
        XCTAssertEqual(app.focusedApp.clipboard, "First one.", "the first restore is still waiting")
        clipboard.timing.quietPeriod = .zero
        await app.dictate(saying: "Second one.")
        await waitUntil { app.focusedApp.clipboard == "what the user copied" }

        XCTAssertEqual(app.focusedApp.blindPastes, ["First one.", "Second one."])
    }

    func testWithHidingOffClipboardHistoryAppsSeeTheDictation() async throws {
        let app = try FlowApp(self)
        await app.launch()
        app.appState.hidesDictationsFromClipboardHistory = false
        app.focusedApp.setClipboard("what the user copied")
        app.focusedApp.focus = .coldBrowser

        await app.dictate(saying: "Hello browser.")
        await waitUntil { app.focusedApp.clipboard == "what the user copied" }

        XCTAssertEqual(app.focusedApp.blindPastes, ["Hello browser."])
        let typesAtPaste = try XCTUnwrap(app.focusedApp.pastedClipboardTypes.last)
        XCTAssertTrue(Set(TranscriptClipboard.markerTypes).isDisjoint(with: typesAtPaste), "types: \(typesAtPaste)")
    }

    func testWithRestoreOffTheDictationStaysOnTheClipboard() async throws {
        let app = try FlowApp(self)
        await app.launch()
        app.appState.restoresClipboardAfterPaste = false
        app.focusedApp.insertionService.transcriptClipboard.timing.timeout = .milliseconds(200)
        app.focusedApp.setClipboard("what the user copied")
        app.focusedApp.focus = .coldBrowser

        await app.dictate(saying: "Keep this one.")
        try await Task.sleep(for: .milliseconds(500))

        XCTAssertEqual(app.focusedApp.blindPastes, ["Keep this one."])
        XCTAssertEqual(app.focusedApp.clipboard, "Keep this one.")
        let typesAtPaste = try XCTUnwrap(app.focusedApp.pastedClipboardTypes.last)
        XCTAssertTrue(Set(TranscriptClipboard.markerTypes).isSubset(of: typesAtPaste), "types: \(typesAtPaste)")
    }

    func testWithoutAccessibilityTheTextIsCopiedAndTheSystemAsksOnce() async throws {
        let app = try FlowApp(self)
        app.accessibilityTrusted = false
        await app.launch()

        await app.dictate(saying: "Hello without access.")
        await app.dictate(saying: "Hello without access.")

        XCTAssertEqual(app.accessibilityPromptCount, 1, "the system dialog shows once per launch")
        XCTAssertEqual(app.focusedApp.text, "")
        XCTAssertEqual(app.focusedApp.clipboard, "Hello without access.")
        XCTAssertEqual(app.appState.recentResults.count, 2)
        XCTAssertEqual(app.appState.floatingIndicatorState, .error(message: app.appState.clipboardOnlyNoticeMessage))
        XCTAssertTrue(app.appState.clipboardOnlyNoticeMessage.contains("Not pasted: Accessibility is off."))
    }

    func testReleasingTheShortcutWhileTheMicrophonePromptIsOpenRecordsNothing() async throws {
        let app = try FlowApp(self)
        let prompt = AsyncGate()
        app.micStatus = .notDetermined
        app.micRequest = {
            await prompt.wait()
            return true
        }
        await app.launch()

        app.hotkeys.onHotkeyDown?()
        await drainScheduledTasks()
        app.hotkeys.onHotkeyUp?()
        await drainScheduledTasks()
        app.micStatus = .authorized
        prompt.open()
        await waitUntil { app.appState.floatingIndicatorState == .error(message: "Hold again to dictate") }

        XCTAssertEqual(app.microphone.startCaptureCallCount, 0, "nothing records after the key is up")
        XCTAssertEqual(app.appState.phase, .ready)

        await app.dictate(saying: "Now it works.")
        XCTAssertEqual(app.focusedApp.text, "Now it works.")
    }

    func testKeyUpStopsTheEngineWarmUpBeforeTheTextIsDecoded() async throws {
        let app = try FlowApp(self)
        await app.launch()
        let decode = AsyncGate()
        app.stubEngine.finalDecodeGate = decode
        app.stubEngine.transcribeResult = .success("Hello world.")
        await app.pressShortcut()
        await waitUntil { app.stubEngine.keepWarmCount >= 2 }

        app.now += 1
        app.hotkeys.onHotkeyUp?()
        await waitUntil { app.stubEngine.decodes.last == .final }
        let callsAtKeyUp = app.stubEngine.keepWarmCount
        try await Task.sleep(for: .milliseconds(600))
        decode.open()
        await waitUntil { app.appState.phase == .ready }

        XCTAssertEqual(app.stubEngine.keepWarmCount, callsAtKeyUp, "no warm-up runs while the text is decoded")
        XCTAssertEqual(app.focusedApp.text, "Hello world.")
    }

    func testWhenTheSpeechEndsInAPauseKeyUpTypesTheTextDecodedAtThePause() async throws {
        let app = try await Self.cohereApp(self, model: .cohereTranscribe2Nano)
        app.stubEngine.answers = ["Book the room for Friday."]
        app.microphone.stopCaptureResult = CapturedAudio(
            samples: try await SpokenAudio.sentence("Book the room for Friday."),
            sampleRate: 48_000
        )

        await app.pressShortcut()
        await waitUntil(timeout: 10) { app.stubEngine.decodes == [.pause] }
        await app.releaseShortcut()

        XCTAssertEqual(app.focusedApp.text, "Book the room for Friday.")
        XCTAssertEqual(app.stubEngine.decodes, [.pause], "key up waits for no decode")
        XCTAssertEqual(app.microphone.releaseTails, [false], "the speech ended before key up, so no release tail")
        XCTAssertEqual(Self.pauseDecodeAnalytics(app), Self.pauseDecode("reused", decodes: 1, kept: 0))
    }

    func testAWordStartedJustBeforeKeyUpIsDecodedAtKeyUp() async throws {
        let app = try await Self.cohereApp(self, model: .cohereTranscribe2Nano)
        app.stubEngine.answers = ["Book the room.", "Book the room. Okay"]
        let wordStart = try await SpokenAudio.start(of: "Okay", seconds: 0.15)
        app.microphone.stopCaptureResult = CapturedAudio(
            samples: try await SpokenAudio.sentence("Book the room.") + wordStart,
            sampleRate: 48_000
        )

        await app.pressShortcut()
        await waitUntil(timeout: 10) { app.stubEngine.decodes == [.pause] }
        await app.releaseShortcut()

        XCTAssertEqual(app.focusedApp.text, "Book the room. Okay")
        XCTAssertEqual(app.stubEngine.decodes, [.pause, .final])
        XCTAssertEqual(app.microphone.releaseTails, [true])
        XCTAssertEqual(Self.pauseDecodeAnalytics(app), Self.pauseDecode("decoded", decodes: 1, kept: 0))
    }

    func testASentenceKeptAtAPauseIsNotDecodedAgain() async throws {
        let app = try await Self.cohereApp(self, model: .cohereTranscribe2)
        app.stubEngine.answers = ["Book the room.", "Book the room. For Friday.", "For Friday."]
        let first = try await SpokenAudio.sentence("Book the room.")
        let second = try await SpokenAudio.sentence("For Friday.")
        app.microphone.stopCaptureResult = CapturedAudio(samples: first, sampleRate: 48_000)

        await app.pressShortcut()
        await waitUntil(timeout: 10) { app.stubEngine.decodes.count == 1 }
        app.microphone.stopCaptureResult = CapturedAudio(samples: first + second, sampleRate: 48_000)
        await waitUntil(timeout: 10) { app.stubEngine.decodes.count == 3 }
        await app.releaseShortcut()

        XCTAssertEqual(app.focusedApp.text, "Book the room. For Friday.")
        XCTAssertEqual(app.stubEngine.decodes, [.pause, .pause, .pause], "key up reuses the decode of the second sentence")
        XCTAssertLessThan(
            app.stubEngine.decodedSeconds[2],
            app.stubEngine.decodedSeconds[1] - 1,
            "after the first sentence is kept, the decode leaves it out"
        )
        XCTAssertEqual(Self.pauseDecodeAnalytics(app), Self.pauseDecode("reused", decodes: 3, kept: 1))
    }

    func testNanoDecodesTheWholeDictationAtEachPause() async throws {
        let app = try await Self.cohereApp(self, model: .cohereTranscribe2Nano)
        app.stubEngine.answers = ["Book the room.", "Book the room. For Friday."]
        let first = try await SpokenAudio.sentence("Book the room.")
        let second = try await SpokenAudio.sentence("For Friday.")
        app.microphone.stopCaptureResult = CapturedAudio(samples: first, sampleRate: 48_000)

        await app.pressShortcut()
        await waitUntil(timeout: 10) { app.stubEngine.decodes.count == 1 }
        app.microphone.stopCaptureResult = CapturedAudio(samples: first + second, sampleRate: 48_000)
        await waitUntil(timeout: 10) { app.stubEngine.decodes.count == 2 }
        await app.releaseShortcut()

        XCTAssertEqual(app.focusedApp.text, "Book the room. For Friday.")
        XCTAssertEqual(app.stubEngine.decodes, [.pause, .pause], "key up reuses the decode of the whole dictation")
        XCTAssertGreaterThan(
            app.stubEngine.decodedSeconds[1],
            app.stubEngine.decodedSeconds[0] + 1,
            "the second decode starts at the start of the dictation"
        )
    }

    /// The Find item of the Edit menu has ⌘F too, and the window's key equivalents run before the menu's.
    func testCommandFOnTheTranscriptsPagePutsTheFocusInTheSearch() async throws {
        let app = try FlowApp(self)
        await app.launch()
        await app.dictate(saying: "Book the Ibex room for Friday.")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: TranscriptsPage(appState: app.appState, onNavigate: { _ in }).frame(width: 720, height: 600))
        var search: NSTextField?
        await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            search = Self.field(placeholder: "Search transcripts", in: window.contentView)
            return search != nil
        }
        let searchHasFocus = { (window.firstResponder as? NSText)?.delegate === search }
        func key(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            )!
        }
        let commandF = key("f", 3, .command)
        XCTAssertFalse(searchHasFocus())

        XCTAssertTrue(window.performKeyEquivalent(with: commandF))
        await waitUntil { searchHasFocus() }

        app.focusedApp.setClipboard("Before the copy")
        window.sendEvent(key("\t", 48))
        await waitUntil { !searchHasFocus() }
        // SwiftUI moves its focus to the list a moment after the key view; with one row, the keys can repeat.
        await waitUntil {
            if app.focusedApp.clipboard == "Book the Ibex room for Friday." {
                return true
            }
            window.sendEvent(key(String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!), 125))
            window.sendEvent(key("\r", 36))
            return false
        }

        XCTAssertTrue(window.performKeyEquivalent(with: commandF), "with a row selected")
        await waitUntil { searchHasFocus() }

        XCTAssertTrue(window.performKeyEquivalent(with: commandF), "with the focus in the search")
        XCTAssertTrue(searchHasFocus())
    }

    private static func field(placeholder: String, in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.placeholderString == placeholder {
            return field
        }
        return view.subviews.lazy.compactMap { field(placeholder: placeholder, in: $0) }.first
    }

    /// The pause decode fields of the last dictation_completed event.
    private static func pauseDecodeAnalytics(_ app: FlowApp) -> [String: AnalyticsValue]? {
        app.analytics.trackedEvents.last { $0.name == "dictation_completed" }?.props.filter { $0.key.hasPrefix("pause_decode") || $0.key == "kept_sentences" }
    }

    private static func pauseDecode(_ outcome: String, decodes: Int, kept: Int) -> [String: AnalyticsValue] {
        ["pause_decode": .label(outcome), "pause_decodes": .int(decodes), "kept_sentences": .int(kept)]
    }

    /// Cohere Transcribe decodes at the pauses of a dictation; the scripted engine stands in for it.
    private static func cohereApp(_ testCase: XCTestCase, model: ASRModelID) async throws -> FlowApp {
        var general = GeneralSettings(onboardingProgress: .finished)
        general.selectedASRModelID = model
        let app = try FlowApp(testCase, general: general)
        await app.launch()
        return app
    }
}

/// Hands-free dictation from the keyboard: double-tap to lock, Esc to discard.
@MainActor
final class HandsFreeFlowTests: XCTestCase {
    private var app: FlowApp!
    private let firstPress = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        try await super.setUp()
        app = try FlowApp(self)
        await app.launch()
        app.stubEngine.transcribeResult = .success("Hello world.")
    }

    private func press(at milliseconds: Int) async {
        app.now = firstPress.addingTimeInterval(Double(milliseconds) / 1_000)
        app.hotkeys.onHotkeyDown?()
        await drainScheduledTasks()
    }

    private func release(at milliseconds: Int) async {
        app.now = firstPress.addingTimeInterval(Double(milliseconds) / 1_000)
        app.hotkeys.onHotkeyUp?()
        await drainScheduledTasks()
    }

    private func doubleTap() async {
        await press(at: 0)
        await release(at: 120)
        await press(at: 260)
        await release(at: 380)
    }

    func testADoubleTapKeepsRecordingUntilTheNextPressTypesIt() async throws {
        await doubleTap()
        try await Task.sleep(for: .seconds(DictationShortcutGesture.tapInterval + 0.15))
        await drainScheduledTasks()

        XCTAssertEqual(app.appState.phase, .recording, "a locked recording outlives the double-tap window")
        XCTAssertTrue(app.hotkeys.isCancelShortcutEnabled, "Esc can discard the locked recording")

        await press(at: 9_000)
        XCTAssertEqual(app.appState.phase, .recording, "the finishing press waits for its release")
        await release(at: 9_100)
        await waitUntil { self.app.appState.phase == .ready }

        XCTAssertEqual(app.focusedApp.text, "Hello world.")
        XCTAssertFalse(app.hotkeys.isCancelShortcutEnabled, "Esc goes back to the apps")
    }

    func testALockedRecordingKeepsTheEngineWarmUntilEscDiscardsIt() async throws {
        await doubleTap()
        await waitUntil { self.app.stubEngine.keepWarmCount >= 3 }

        app.hotkeys.onCancel?()
        await waitUntil { self.app.appState.phase == .ready }
        let callsAtDiscard = app.stubEngine.keepWarmCount
        try await Task.sleep(for: .milliseconds(600))

        XCTAssertEqual(app.stubEngine.keepWarmCount, callsAtDiscard, "no warm-up runs after the recording ends")
    }

    func testEscDiscardsALockedRecordingAndTypesNothing() async throws {
        await doubleTap()

        app.hotkeys.onCancel?()
        await waitUntil { self.app.appState.phase == .ready }

        XCTAssertEqual(app.focusedApp.text, "")
        XCTAssertTrue(app.appState.recentResults.isEmpty)
        XCTAssertEqual(app.appState.floatingIndicatorState, .error(message: "Dictation canceled"))
        XCTAssertFalse(app.hotkeys.isCancelShortcutEnabled)
    }
}

/// Steady noise with no voice in it: a fan and a mains hum.
private enum RoomNoise {
    static func make(seconds: Double, sampleRate: Int = 48_000) -> [Float] {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        return (0 ..< Int(seconds * Double(sampleRate))).map { index in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let hiss = Float(Int64(bitPattern: state >> 11) % 1_000) / 1_000 * 0.02
            let hum = 0.02 * Float(sin(2 * Double.pi * 50 * Double(index) / Double(sampleRate)))
            return hiss + hum
        }
    }
}
