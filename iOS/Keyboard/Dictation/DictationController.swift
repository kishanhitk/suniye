import AVFAudio
import SuniyeAnalytics
import SuniyeTyping
import UIKit
import os

/// What the bar shows for dictation.
enum DictationState: Equatable {
    case ready
    case listening
    case transcribing
    /// Apple Intelligence corrects and formats the text before it goes in.
    case formatting
    /// The text went in, and Undo can take it out.
    case inserted(String)
    case message(DictationMessage)
    /// The keyboard cannot record in this app, and the Suniye app can.
    case offer
    /// The app records, or makes the text of what it recorded.
    case remote(RemoteDictation.Recording)
    /// The text of the app's last dictation waits for Insert.
    case waiting(RemoteDictation.Waiting)
}

enum DictationMessage: Equatable {
    case noFullAccess
    case noSpeech
    case microphoneDenied
    case interrupted
    case setupNeeded
    case openFailed
    /// The app's dictation that the user stopped from the keyboard ended with no text.
    case noRemoteText

    var text: String {
        switch self {
        case .noFullAccess: String(localized: "Allow Full Access to dictate")
        case .noSpeech: String(localized: "No speech detected. Try a short phrase.")
        case .microphoneDenied: String(localized: "Microphone access was denied.")
        case .interrupted: String(localized: "Audio capture was interrupted. Try again.")
        case .setupNeeded: String(localized: "Open Suniye to set up dictation.")
        case .openFailed: String(localized: "Open the Suniye app to record.")
        case .noRemoteText: String(localized: "No text came back. Try again.")
        }
    }

    var detail: String? {
        self == .noFullAccess ? String(localized: "Settings › Apps › Suniye › Keyboards") : nil
    }

    var isWarning: Bool { self != .noFullAccess }
}

/// The field, and the text on the two sides of the cursor.
private struct TextAround: Equatable {
    let document: UUID
    let before: String
    let after: String
}

/// One dictation at a time: the Suniye key starts it on touch-down, a hold of 300 ms or more stops
/// it on release, and a shorter tap leaves it listening until the check mark. The text goes in at
/// the cursor, and Undo takes it out again. Apple Speech gives the live words. Nano gives the text
/// of a dictation that it can take when it is ready at the stop, and Apple Speech otherwise.
///
/// Where the keyboard cannot record, the Suniye app records for it: the bar follows the app's
/// dictation, and the app's text goes in with Insert, or by itself when the user stopped the
/// dictation from the keyboard.
final class DictationController {
    var onChange: ((DictationState) -> Void)?
    /// Opens the app to record. Returns false when iOS did not open it.
    var openApp: (() async -> Bool)?
    /// After the controller has changed the text, so that the typing engine reads it again.
    var onEdit: (() -> Void)?
    /// The preview of a busy dictation. Each dictation starts with an empty one.
    var onPreview: ((DictationPreview) -> Void)?
    private(set) var state: DictationState = .ready {
        didSet {
            if state != oldValue { onChange?(state) }
        }
    }

    /// A dictation listens or its text is on its way.
    var isBusy: Bool { state == .listening || state == .transcribing || state == .formatting }
    let voice = DotScopeVoice()

    private static let holdToStop: Duration = .milliseconds(300)
    /// The preview covers the keys until the text comes, so a speech model that never answers
    /// must not keep it there.
    private static let transcriptionLimit: Duration = .seconds(15)
    private nonisolated static let log = Logger(category: "dictation")

    private let target: ProxyTarget
    private let live: LiveText
    private unowned let host: UIView
    private lazy var microphone = makeMicrophone()
    private let tap: UIImpactFeedbackGenerator
    private let alert: UINotificationFeedbackGenerator
    private var dictation = 0
    private var pressedAt: ContinuousClock.Instant?
    private let nano: NanoEngine?
    private let analytics: SpoolingAnalytics?
    private var record: DictationRecord?
    private var transcription: Transcription?
    /// The speech models of the dictations that the keyboard left before their text came.
    private var leftTranscriptions: [Transcription] = []
    /// The microphone went away during this dictation.
    private var wasInterrupted = false
    /// Magic Format's run on the dictated text, which goes in as it is when the user taps the
    /// preview.
    private var formatting: (text: String, task: Task<Void, Never>)?
    private let transcripts = TranscriptStore()
    /// The field and the text around the cursor when the user stopped the app's dictation from the
    /// keyboard. The app's text goes in when it comes, if the field, the text and the cursor are
    /// still the same.
    private var remoteInsertion: TextAround?
    /// Reads the app's record while the bar shows it, so that the bar learns when the app ended.
    private var remoteWatch: Task<Void, Never>?

    init(target: ProxyTarget, view: UIView, nano: NanoEngine?, analytics: SpoolingAnalytics?) {
        self.target = target
        live = LiveText(target: target)
        self.nano = nano
        self.analytics = analytics
        host = view
        tap = UIImpactFeedbackGenerator(style: .light, view: view)
        alert = UINotificationFeedbackGenerator(view: view)
    }

    /// Loads the recorder's web page, so that the first dictation does not wait for it.
    func prepare() {
        _ = microphone
    }

    /// Touch-down on the Suniye key, or on the check mark in its place.
    func keyDown(hasFullAccess: Bool) {
        switch state {
        case .transcribing, .formatting:
            return
        case .listening:
            stop()
        case .remote(let recording):
            if recording.phase == .recording {
                stopRemote()
            }
        case .ready, .inserted, .message, .offer, .waiting:
            guard hasFullAccess else {
                show(.noFullAccess)
                return
            }
            dismissWaiting()
            start()
        }
    }

    func keyUp() {
        guard state == .listening, let pressedAt else { return }
        self.pressedAt = nil
        if ContinuousClock.now - pressedAt >= Self.holdToStop {
            stop()
        }
    }

    /// A tap on the preview: the dictation stops as with the check mark, and during Magic Format
    /// the text goes in as it was dictated. Returns false when there is nothing to finish.
    func finish() -> Bool {
        switch state {
        case .listening:
            stop()
            return true
        case .formatting:
            guard let formatting else { return false }
            self.formatting = nil
            formatting.task.cancel()
            record?.formatted(fallback: .skipped)
            insert(formatting.text)
            trackCompleted(formatting.text)
            return true
        case .ready, .transcribing, .inserted, .message, .offer, .remote, .waiting:
            return false
        }
    }

    func cancel() {
        if case .remote = state {
            remoteInsertion = nil
            remoteWatch?.cancel()
            remoteWatch = nil
            DarwinSignal.cancelRecording.post()
            state = .ready
            return
        }
        guard isBusy else { return }
        trackCancel()
        end()
        state = .ready
    }

    /// The chip in the place of the words: Open in the offer, Insert for the app's text.
    func chip() {
        switch state {
        case .offer:
            state = .ready
            Task {
                guard await openApp?() != true, state == .ready else { return }
                fail(.openFailed)
            }
        case .waiting(let waiting):
            RemoteDictation.clearWaiting(waiting.id)
            insertRemote(waiting.text)
        case .ready, .listening, .transcribing, .formatting, .inserted, .message, .remote:
            break
        }
    }

    /// Shows what the app's dictation does, or the text that it left. Call it when the keyboard
    /// appears and when the app signals a change.
    func syncRemote() {
        guard !isBusy else { return }
        if let recording = RemoteDictation.recording {
            let phaseChanged = if case .remote(let shown) = state { shown.phase != recording.phase } else { true }
            state = .remote(recording)
            if phaseChanged {
                VoiceOver.announce(Self.announcement(of: recording.phase))
            }
            watchRemote()
            return
        }
        remoteWatch?.cancel()
        remoteWatch = nil
        if let waiting = RemoteDictation.waiting {
            let insertsHere = remoteInsertion == textAround
            remoteInsertion = nil
            if insertsHere {
                RemoteDictation.clearWaiting(waiting.id)
                insertRemote(waiting.text)
            } else if state != .waiting(waiting) {
                state = .waiting(waiting)
                VoiceOver.announce(String(localized: "Text ready to insert"))
            }
            return
        }
        if remoteInsertion != nil {
            remoteInsertion = nil
            fail(.noRemoteText)
            return
        }
        switch state {
        case .remote, .waiting: state = .ready
        case .ready, .listening, .transcribing, .formatting, .inserted, .message, .offer: break
        }
    }

    func undo() {
        guard case .inserted(let text) = state else { return }
        if canUndo(text) {
            for _ in text { target.deleteBackward() }
            onEdit?()
        }
        state = .ready
    }

    /// A key changed the text: a message, the Undo offer or the app's offers go away. The app's
    /// text stays in Transcripts.
    func typed() {
        switch state {
        case .inserted, .message, .offer:
            state = .ready
        case .waiting:
            dismissWaiting()
            state = .ready
        case .ready, .listening, .transcribing, .formatting, .remote:
            break
        }
    }

    /// The user or the host app changed the text or the selection. Undo stays only while it can
    /// still work. When the live words became plain text, the dictation stops, and its text goes
    /// only to Transcripts.
    func textDidChange() {
        if isBusy, !live.isIntact {
            live.detach()
            if state == .listening { stop() }
        }
        if case .inserted(let text) = state, !canUndo(text) {
            state = .ready
        }
    }

    func memoryWarning() {
        transcription?.memoryWarning()
        leftTranscriptions.forEach { $0.memoryWarning() }
    }

    /// The keyboard is going away, or its dictation controls are. A dictation that has no text yet
    /// ends here, and its text goes to Transcripts. The app's dictation goes on.
    func reset() {
        if isBusy {
            trackCancel()
            saveLeftDictation()
            end()
        }
        remoteWatch?.cancel()
        remoteWatch = nil
        remoteInsertion = nil
        state = .ready
    }

    private func start() {
        dictation += 1
        let current = dictation
        pressedAt = .now
        transcription = Transcription(nano: nano) { [weak self] preview in
            self?.publish(preview, of: current)
        } onFailure: { [weak self] in
            guard let self, current == dictation else { return }
            end()
            analytics?.track(.error(type: .transcription, code: .notFound))
            fail(.setupNeeded)
        }
        record = DictationRecord(source: .keyboard, destination: .systemInsertion, insertion: .textDocumentProxy)
        wasInterrupted = false
        live.begin()
        voice.loudness = AudioLevelMeter.silentLoudness
        onPreview?(DictationPreview())
        state = .listening
        tap.impactOccurred()
        VoiceOver.announce(String(localized: "Listening"))
        microphone.start()
    }

    /// The microphone stops after the tail, and the text comes when its last samples are in.
    private func stop() {
        awaitText()
        let current = dictation
        Task {
            try? await Task.sleep(for: Transcription.captureTail)
            guard current == dictation else { return }
            microphone.stop()
        }
    }

    /// The dictation listens no more. Its text has `transcriptionLimit` to come.
    private func awaitText() {
        pressedAt = nil
        record?.stop()
        state = .transcribing
        tap.impactOccurred()
        VoiceOver.announce(String(localized: "Transcribing"))
        let current = dictation
        Task {
            try? await Task.sleep(for: Transcription.captureTail + Self.transcriptionLimit)
            guard current == dictation, state == .transcribing else { return }
            if let fallback = transcription?.fallback, !fallback.isEmpty {
                Self.log.error("Nano gave no text in time")
                complete(with: .apple(fallback, because: .timeout))
            } else {
                Self.log.error("No text in time")
                end()
                analytics?.track(.error(type: .transcription, code: .timeout))
                fail(.interrupted)
            }
        }
    }

    private func transcribe(_ current: Int) async {
        guard let transcription, current == dictation, state == .transcribing else { return }
        record?.startTranscribing()
        let heard = await transcription.text()
        // When Apple Speech did not start, its failure has ended the dictation.
        guard current == dictation, state == .transcribing else { return }
        if let heard {
            complete(with: heard)
        } else {
            dropSpeech()
            record = nil
            analytics?.track(.error(type: .transcription, code: .unknown))
            fail(.interrupted)
        }
    }

    /// The text goes in, after Magic Format when it is on, or the message says that there was no
    /// speech. Transcripts gets the dictated text before Magic Format runs, so that the text stays
    /// when iOS ends the keyboard meanwhile.
    private func complete(with heard: Transcription.Heard) {
        dropSpeech()
        guard let text = heard.text else {
            record = nil
            analytics?.track(.dictationEmpty(reason: .noSpeech))
            fail(wasInterrupted ? .interrupted : .noSpeech)
            return
        }
        record?.transcribed(appleReason: heard.appleReason)
        let transcript = Transcript(text: text)
        guard MagicFormat.isOn else {
            insert(text)
            trackCompleted(text)
            save(transcript)
            return
        }
        live.show(text)
        state = .formatting
        record?.startFormatting()
        VoiceOver.announce(String(localized: "Formatting"))
        let current = dictation
        let transcripts = transcripts
        // When the keyboard goes away first, the formatted text still goes to Transcripts.
        let task = Task {
            await Self.write(transcript, to: transcripts)
            let outcome = await MagicFormat.format(text)
            let formatted = transcript.formatted(outcome.text)
            guard !Task.isCancelled else { return }
            if current == dictation, state == .formatting {
                formatting = nil
                record?.formatted(fallback: outcome.fallback)
                insert(formatted.text)
                trackCompleted(formatted.text)
            }
            if formatted != transcript {
                await Self.write(formatted, to: transcripts, ifStillThere: true)
            }
        }
        formatting = (text, task)
    }

    /// The dictation's text goes in over its live words. After the host app made the live words
    /// plain text, nothing more goes in: the text is in Transcripts.
    private func insert(_ transcript: String) {
        guard let text = live.commit(transcript) else {
            state = .ready
            VoiceOver.announce(String(localized: "Saved to Transcripts."))
            return
        }
        inserted(text, transcript: transcript)
    }

    /// The app's text goes in at the cursor.
    private func insertRemote(_ transcript: String) {
        let text = DictationText.insertion(transcript, after: target.textBeforeCursor)
        target.insert(text)
        inserted(text, transcript: transcript)
    }

    private func inserted(_ text: String, transcript: String) {
        onEdit?()
        state = .inserted(text)
        VoiceOver.announce(transcript)
    }

    private func stopRemote() {
        remoteInsertion = textAround
        tap.impactOccurred()
        DarwinSignal.stopRecording.post()
    }

    /// The app writes its record every heartbeat. When it stops, the record times out, and the
    /// bar follows within a second.
    private func watchRemote() {
        guard remoteWatch == nil else { return }
        remoteWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                if RemoteDictation.recording == nil {
                    remoteWatch = nil
                    syncRemote()
                    return
                }
            }
        }
    }

    private func dismissWaiting() {
        if case .waiting(let waiting) = state {
            RemoteDictation.clearWaiting(waiting.id)
        }
    }

    /// Each dictation goes to the app's transcripts.
    private func save(_ transcript: Transcript) {
        let transcripts = transcripts
        Task(priority: .utility) { await Self.write(transcript, to: transcripts) }
    }

    /// Writes off the main actor, and tells the app. With `ifStillThere`, Magic Format's text goes
    /// over the dictated text only when the user did not delete the transcript meanwhile.
    @concurrent private nonisolated static func write(
        _ transcript: Transcript,
        to transcripts: TranscriptStore?,
        ifStillThere: Bool = false
    ) async {
        guard let transcripts else { return }
        do {
            if ifStillThere {
                guard try transcripts.replace(transcript) else { return }
            } else {
                try transcripts.add(transcript)
            }
            DarwinSignal.transcriptsChanged.post()
        } catch {
            log.error("The transcript was not saved: \(error, privacy: .public)")
        }
    }

    private func publish(_ preview: DictationPreview, of current: Int) {
        guard current == dictation, isBusy else { return }
        onPreview?(preview)
        if state != .formatting {
            live.show(preview)
        }
    }

    private var textAround: TextAround {
        TextAround(document: target.documentIdentifier, before: target.textBeforeCursor, after: target.textAfterCursor)
    }

    private func canUndo(_ text: String) -> Bool {
        !target.hasSelection && DictationText.canRemove(text, before: target.textBeforeCursor)
    }

    private func handle(_ event: WebMicrophone.Event) {
        switch event {
        case .started(let rate):
            transcription?.begin(sampleRate: rate)
            record?.listening()
        case .samples(let samples):
            guard isBusy else { return }
            if state == .listening {
                voice.loudness = Self.loudness(samples)
            }
            transcription?.append(samples)
        case .failed(let failure):
            guard isBusy else { return }
            switch failure {
            case .denied:
                end()
                analytics?.track(.dictationBlocked(reason: .micDenied))
                fail(.microphoneDenied)
            case .unavailable:
                end()
                analytics?.track(.dictationBlocked(reason: .micUnavailable))
                Task { await Self.letOtherAudioResume() }
                alert.notificationOccurred(.warning)
                state = .offer
                VoiceOver.announce(String(localized: "Records in the Suniye app"))
            case .interrupted:
                analytics?.track(.audioCaptureInterrupted(reason: .unknown))
                Task { await Self.letOtherAudioResume() }
                transcribeInterrupted()
            }
        case .stopped:
            Task { await Self.letOtherAudioResume() }
            if state == .transcribing {
                let current = dictation
                Task { await transcribe(current) }
            }
        }
    }

    /// The microphone went away while the dictation listened, or in the tail after the stop. No
    /// `stopped` comes, and the audio so far gives the text.
    private func transcribeInterrupted() {
        guard state == .listening || state == .transcribing else { return }
        wasInterrupted = true
        if state == .listening {
            awaitText()
        }
        let current = dictation
        Task { await transcribe(current) }
    }

    /// The text of a dictation that listens or transcribes goes to Transcripts, with Magic Format
    /// when it is on. The keyboard that took the dictation can be gone when the text comes.
    private func saveLeftDictation() {
        guard state == .listening || state == .transcribing, let transcription else { return }
        self.transcription = nil
        leftTranscriptions.append(transcription)
        let transcripts = transcripts
        let saved = Self.askForTime("Save a dictation")
        Task { [weak self] in
            defer { saved.signal() }
            let text = await transcription.text()?.text
            self?.leftTranscriptions.removeAll { $0 === transcription }
            guard let text else { return }
            let transcript = Transcript(text: text)
            await Self.write(transcript, to: transcripts)
            guard MagicFormat.isOn else { return }
            let formatted = transcript.formatted(await MagicFormat.format(text).text)
            if formatted != transcript {
                await Self.write(formatted, to: transcripts, ifStillThere: true)
            }
        }
    }

    /// Asks iOS to keep the hidden keyboard running until the returned semaphore is signaled, iOS
    /// ends the time, or 60 s pass.
    private nonisolated static func askForTime(_ reason: String) -> DispatchSemaphore {
        let done = DispatchSemaphore(value: 0)
        ProcessInfo.processInfo.performExpiringActivity(withReason: reason) { expired in
            if expired {
                done.signal()
            } else {
                _ = done.wait(timeout: .now() + 60)
            }
        }
        return done
    }

    /// Stops the microphone and the speech models.
    private func end() {
        dictation += 1
        record = nil
        pressedAt = nil
        microphone.stop()
        live.clear()
        voice.loudness = AudioLevelMeter.silentLoudness
        dropSpeech()
        // Magic Format runs on, so that Transcripts gets its text.
        formatting = nil
    }

    /// The text of the dictation went in.
    private func trackCompleted(_ text: String) {
        if let record, !live.isDetached {
            analytics?.track(record.completed(text))
        }
        record = nil
    }

    private func trackCancel() {
        let stage: DictationCancelStage? = switch state {
        case .listening: .recording
        case .transcribing: .transcribing
        case .formatting: .formatting
        case .ready, .inserted, .message, .offer, .remote, .waiting: nil
        }
        if let stage {
            analytics?.track(.dictationCancelled(stage: stage))
        }
    }

    private func dropSpeech() {
        transcription?.cancel()
        transcription = nil
    }

    private func fail(_ message: DictationMessage) {
        live.clear()
        alert.notificationOccurred(.warning)
        show(message)
    }

    private func show(_ message: DictationMessage) {
        state = .message(message)
        VoiceOver.announce(message.text)
    }

    /// Players that the recording stopped resume only when an app ends its own audio session
    /// with that notice. The calls can block, so they run off the main actor.
    @concurrent private nonisolated static func letOtherAudioResume() async {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setActive(true)
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            log.error("The audio session did not let other audio resume: \(error, privacy: .public)")
        }
    }

    private static func announcement(of phase: RemoteDictation.Recording.Phase) -> String {
        switch phase {
        case .recording: String(localized: "Recording in Suniye")
        case .transcribing: String(localized: "Transcribing")
        case .formatting: String(localized: "Formatting")
        }
    }

    private func makeMicrophone() -> WebMicrophone {
        let microphone = WebMicrophone(host: host)
        microphone.onEvent = { [weak self] event in self?.handle(event) }
        return microphone
    }

    private static func loudness(_ samples: Data) -> Float {
        samples.withUnsafeBytes { bytes in
            let values = bytes.bindMemory(to: Int16.self)
            guard !values.isEmpty else { return AudioLevelMeter.silentLoudness }
            var sum: Float = 0
            for value in values {
                let sample = Float(value) / 32768
                sum += sample * sample
            }
            return AudioLevelMeter.loudness(rms: (sum / Float(values.count)).squareRoot())
        }
    }
}
