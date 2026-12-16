import SuniyeAnalytics
import SwiftUI
import UIKit

/// First run: the welcome, a first dictation in the app, the keyboard in Settings, a first
/// dictation with the keyboard, and what else Suniye does.
struct SetupFlow: View {
    let library: TranscriptLibrary
    let installer: NanoInstaller?
    let dictation: AppDictation
    let finish: () -> Void

    private enum Step: String {
        case welcome
        case speak
        case addKeyboard
        case tryKeyboard
        case more

        var name: OnboardingStepName {
            switch self {
            case .welcome: .welcome
            case .speak: .speak
            case .addKeyboard: .addKeyboard
            case .tryKeyboard: .tryKeyboard
            case .more: .more
            }
        }
    }

    /// Kept across launches: iOS ends the app when the user changes its Microphone setting, and
    /// can end it while the user adds the keyboard.
    @AppStorage("setupStep") private var step = Step.welcome
    /// Settings opened from the keyboard step. The next return to the app goes on to the practice field.
    @AppStorage("setupInSettings") private var inSettings = false
    @State private var shownAt = ContinuousClock.now
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.analytics) private var analytics

    var body: some View {
        ZStack {
            switch step {
            case .welcome:
                WelcomeStep { go(to: .speak) }
            case .speak:
                SpeakStep(dictation: dictation, installer: installer, openSettings: openSettings) {
                    dictation.cancel()
                    Task {
                        // A skipped dictation did not ask, and the keyboard needs the app to have it.
                        await AppDictation.allowMicrophone()
                        go(to: .addKeyboard)
                    }
                }
            case .addKeyboard:
                AddKeyboardStep {
                    inSettings = true
                    openSettings()
                }
            case .tryKeyboard:
                TryKeyboardStep(library: library, openSettings: openSettings) { go(to: .more) }
            case .more:
                MoreStep {
                    track(.completed)
                    finish()
                }
            }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                returnFromSettings()
            }
        }
        .onAppear {
            // iOS ended the app while the user was in Settings for the keyboard.
            if inSettings, step == .addKeyboard {
                inSettings = false
                step = .tryKeyboard
            }
            track(step.name, resumed: step == .welcome ? nil : true)
        }
    }

    private func returnFromSettings() {
        guard inSettings, step == .addKeyboard else { return }
        inSettings = false
        go(to: .tryKeyboard)
    }

    private func go(to next: Step) {
        withAnimation(.smooth(duration: 0.35)) { step = next }
        track(next.name)
    }

    private func track(_ step: OnboardingStepName, resumed: Bool? = nil) {
        analytics.track(.onboardingStep(step: step, granted: nil, resumed: resumed, elapsedMs: (ContinuousClock.now - shownAt).milliseconds))
    }

    private func openSettings() {
        openURL(.settings)
    }
}

enum SetupLayout {
    static let bottomInset: CGFloat = 8
}

extension View {
    /// The card of the setup steps.
    func setupCard() -> some View {
        background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.05), radius: 5, y: 4)
    }
}

/// The title and the line under it, at the top of a setup step.
struct SetupTitle: View {
    let title: LocalizedStringResource
    let detail: LocalizedStringResource?
    let top: CGFloat

    init(_ title: LocalizedStringResource, detail: LocalizedStringResource? = nil, top: CGFloat = 50) {
        self.title = title
        self.detail = detail
        self.top = top
    }

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.system(size: 28, weight: .semibold))
                .tracking(-0.5)
                .foregroundStyle(Palette.ink)
            if let detail {
                Text(detail)
                    .font(.system(size: 17))
                    .foregroundStyle(Palette.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, top)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A quiet text button under the main button.
private struct QuietButton: View {
    let title: LocalizedStringResource
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15))
                .foregroundStyle(Palette.secondary)
                .frame(minHeight: 44)
                .padding(.horizontal, 8)
        }
    }
}

private struct WelcomeStep: View {
    let next: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            SuniyeMark(size: 96)
            Text("Speak freely.")
                .font(.system(size: 44, weight: .medium))
                .tracking(-0.8)
                .foregroundStyle(Palette.ink)
                .padding(.top, 44)
                .accessibilityAddTraits(.isHeader)
            Text("Built for speed and privacy.\nRuns entirely on your iPhone.")
                .font(.system(size: 17))
                .lineSpacing(4)
                .foregroundStyle(Palette.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 14)
            Spacer(minLength: 24)
            Spacer(minLength: 24)
            Button("Try your first dictation", action: next)
                .buttonStyle(PrimaryButtonStyle())
            AnalyticsLine()
                .padding(.bottom, SetupLayout.bottomInset)
        }
    }
}

/// The line about anonymous stats on the welcome screen, with a button that turns them off.
private struct AnalyticsLine: View {
    @State private var shares = AnalyticsStorage.store?.isEnabled ?? true
    @AccessibilityFocusState private var lineFocused: Bool
    @Environment(\.analytics) private var analytics

    var body: some View {
        HStack(spacing: 4) {
            Text(shares ? "Anonymous stats ·" : "Anonymous stats are off")
                .accessibilityFocused($lineFocused)
            if shares {
                Button {
                    analytics.setEnabled(false)
                    shares = false
                    lineFocused = true
                } label: {
                    Text("Turn off")
                        .underline()
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Turn off anonymous usage stats")
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Palette.tertiary)
        .frame(minHeight: 44)
    }
}

private struct SpeakStep: View {
    let dictation: AppDictation
    let installer: NanoInstaller?
    let openSettings: () -> Void
    let next: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if dictation.state == .failed(.microphoneDenied) {
                SetupTitle("Try your first dictation")
            } else {
                SetupTitle("Try your first dictation", detail: "Tap or hold the key below and say:")
                Text("“Send the report by Friday morning.”")
                    .font(.system(size: 17))
                    .foregroundStyle(Palette.tertiary)
            }

            DictationTextField(dictation: dictation)
                .padding(.top, 34)

            if let installer, installer.state != .ready, !isDone {
                NanoStatus(installer: installer)
                    .padding(.horizontal, 4)
                    .padding(.top, 20)
            }

            Spacer(minLength: 24)

            DictationPlate(dictation: dictation)
                .frame(height: 120)

            VStack(spacing: 10) {
                if isDone {
                    Button("Continue", action: next)
                        .buttonStyle(PrimaryButtonStyle())
                } else if dictation.state == .failed(.microphoneDenied) {
                    Button("Open Settings", action: openSettings)
                        .buttonStyle(PrimaryButtonStyle())
                    QuietButton(title: "Skip for now", action: next)
                } else {
                    QuietButton(title: "Skip for now", action: next)
                }
            }
            .frame(minHeight: 106, alignment: .bottom)
            .padding(.top, 20)
            .padding(.bottom, SetupLayout.bottomInset)
        }
    }

    private var isDone: Bool {
        if case .done = dictation.state { true } else { false }
    }
}

/// The words of the dictation: what Apple Speech hears while the user speaks, then the text.
private struct DictationTextField: View {
    let dictation: AppDictation

    var body: some View {
        Group {
            switch dictation.state {
            case .ready, .starting:
                Text("Your words will appear here.")
                    .foregroundStyle(Palette.tertiary)
            case .listening, .transcribing, .formatting:
                if dictation.preview.isEmpty {
                    Text(dictation.status)
                        .foregroundStyle(Palette.tertiary)
                } else {
                    Text("\(dictation.preview.settled) \(Text(dictation.preview.tentative).foregroundStyle(Palette.tertiary))")
                        .foregroundStyle(Palette.ink)
                }
            case .done(let transcript):
                Text(transcript.text)
                    .foregroundStyle(Palette.ink)
            case .failed(let failure):
                Text(failure.message)
                    .foregroundStyle(Palette.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .multilineTextAlignment(.center)
            }
        }
        .font(.system(size: 17))
        .lineSpacing(3)
        .frame(maxWidth: .infinity, minHeight: 96, maxHeight: 168, alignment: .topLeading)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(Palette.field, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

/// The dark plate that records: tap to start and tap again to stop, or hold and release.
struct DictationPlate: View {
    let dictation: AppDictation
    @State private var pressedAt: Date?
    /// The press that is down started the dictation, so a hold ends it at the release.
    @State private var pressStarted = false

    private static let holdThreshold: TimeInterval = 0.35

    var body: some View {
        let listening = isListening
        ZStack {
            Palette.plate
            if dictation.isBusy {
                DictationField(stage: dictation.stage, voice: dictation.voice)
                    .transition(.opacity)
            } else {
                WaveMark()
                    .stroke(Palette.onPlate, style: StrokeStyle(lineWidth: WaveMark.lineWidth(for: 20), lineCap: .round, lineJoin: .round))
                    .frame(width: 52, height: 20)
                    .opacity(isEnabled ? 0.92 : 0.35)
                    .offset(y: -10)
                    .transition(.opacity)
            }
            VStack {
                Spacer()
                Text(listening ? "Done" : "Tap or hold to talk")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.onPlate)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Palette.plate, in: Capsule())
                    .opacity(isEnabled ? (listening ? 1 : 0.72) : 0.4)
                    .padding(.bottom, 12)
                    .contentTransition(.opacity)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 1))
        .scaleEffect(pressedAt == nil ? 1 : 0.985)
        .animation(.easeOut(duration: 0.1), value: pressedAt == nil)
        .animation(.easeOut(duration: 0.2), value: dictation.isBusy)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .gesture(press)
        .disabled(!isEnabled)
        .accessibilityElement()
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggle() }
        .sensoryFeedback(.impact(weight: .medium), trigger: listening)
    }

    private var isEnabled: Bool {
        dictation.state != .failed(.microphoneDenied) && dictation.state != .transcribing && dictation.state != .formatting
    }

    private var isListening: Bool {
        if case .listening = dictation.state { true } else { false }
    }

    private var accessibilityLabel: LocalizedStringResource {
        switch dictation.state {
        case .listening: "Done"
        case .transcribing: "Transcribing"
        case .formatting: "Formatting"
        case .ready, .starting, .done, .failed: "Tap or hold to talk"
        }
    }

    private var press: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard pressedAt == nil else { return }
                pressedAt = .now
                pressStarted = !dictation.isBusy
                if pressStarted {
                    Task { await dictation.start(for: .setup) }
                }
            }
            .onEnded { _ in
                let held = pressedAt.map { Date.now.timeIntervalSince($0) } ?? 0
                pressedAt = nil
                if isListening, !pressStarted || held >= Self.holdThreshold {
                    Task { await dictation.stop() }
                } else if pressStarted, held >= Self.holdThreshold, dictation.state == .starting {
                    // The microphone did not start during the hold, so no audio is lost.
                    dictation.cancel()
                }
            }
    }

    private func toggle() {
        if isListening {
            Task { await dictation.stop() }
        } else if !dictation.isBusy {
            Task { await dictation.start(for: .setup) }
        }
    }
}

/// The download of the on-device speech model, while it is not ready.
private struct NanoStatus: View {
    let installer: NanoInstaller

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title)
                    .foregroundStyle(Palette.secondary)
                Spacer(minLength: 0)
                if let value {
                    Text(value)
                        .monospacedDigit()
                        .foregroundStyle(Palette.ink)
                }
            }
            .font(.system(size: 15))
            if case .downloading(let fraction) = installer.state {
                ProgressView(value: fraction)
                    .tint(Palette.ink)
            }
            Text("Apple Speech works until it’s ready.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.tertiary)
            if case .failed(let failure) = installer.state {
                Button {
                    Task { await installer.start() }
                } label: {
                    Text(failure.retry)
                        .font(.system(size: 15, weight: .semibold))
                        .underline()
                        .foregroundStyle(Palette.ink)
                        .frame(minHeight: 44)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var title: LocalizedStringResource {
        switch installer.state {
        case .downloading: "Downloading speech model"
        case .paused(_, .noWiFi): "Waiting for Wi-Fi"
        case .paused(_, .lowDataMode): "Paused by Low Data Mode"
        case .preparing: "Getting the speech model ready"
        case .ready: "Speech model ready"
        case .failed(.storage(let bytes)): "Free up \(bytes.formatted(.byteCount(style: .file))) for the speech model"
        case .failed(.download): "The speech model did not download"
        case .failed(.install): "The speech model did not install"
        }
    }

    private var value: String? {
        switch installer.state {
        case .downloading(let fraction): fraction.formatted(.percent.precision(.fractionLength(0)))
        case .paused: NanoRelease.current.bytes.formatted(.byteCount(style: .file))
        case .preparing, .ready, .failed: nil
        }
    }
}

private struct TryKeyboardStep: View {
    let library: TranscriptLibrary
    let openSettings: () -> Void
    let next: () -> Void
    @State private var text = ""
    @State private var since = Date.now

    var body: some View {
        let dictated = library.hasDictation(since: since)
        VStack(alignment: .leading, spacing: 0) {
            SetupTitle("Dictate anywhere", detail: "Switch to Suniye with the globe key, then tap or hold to talk.", top: 26)
            if dictated {
                ReadyCard()
                    .padding(.top, 24)
                    .transition(.opacity)
            }
            PracticeField(text: $text)
                .padding(.top, dictated ? 18 : 24)
            if dictated {
                Button("Continue", action: next)
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.top, 24)
            } else {
                Text("If Suniye asks for Full Access, turn it on in Settings.")
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.secondary)
                    .padding(.horizontal, 4)
                    .padding(.top, 16)
                Button(action: openSettings) {
                    Text("Open Settings")
                        .font(.system(size: 15, weight: .semibold))
                        .underline()
                        .foregroundStyle(Palette.ink)
                        .frame(minHeight: 44)
                }
                .padding(.horizontal, 4)
                QuietButton(title: "Skip for now", action: next)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .animation(.easeOut(duration: 0.2), value: dictated)
        .sensoryFeedback(.success, trigger: dictated) { _, now in now }
    }
}

private struct MoreStep: View {
    let finish: () -> Void
    @AppStorage(.magicFormat) private var magicFormat: Bool
    @Environment(\.analytics) private var analytics

    private struct Feature: Identifiable {
        let symbol: String
        let title: LocalizedStringResource
        let detail: LocalizedStringResource
        /// The row turns Magic Format on and off.
        var isMagicFormat = false
        var id: String { symbol }
    }

    /// Magic Format shows only where Apple Intelligence can run it.
    private var features: [Feature] {
        var features = [
            Feature(symbol: "clock", title: "Transcripts", detail: "Every dictation is saved here. Copy it again at any time."),
            Feature(symbol: "arrow.uturn.backward", title: "Undo", detail: "Tap Undo right after an insert to take it back."),
        ]
        if MagicFormat.isAvailable {
            features.insert(Feature(symbol: "sparkles", title: "Magic Format", detail: "Corrects and formats your text before it’s inserted.", isMagicFormat: true), at: 0)
        }
        return features
    }

    var body: some View {
        VStack(spacing: 0) {
            SetupTitle("There’s more when you need it")
                .padding(.horizontal, 12)

            VStack(spacing: 0) {
                ForEach(Array(features.enumerated()), id: \.element.id) { index, feature in
                    Group {
                        if feature.isMagicFormat {
                            Toggle(isOn: Binding(get: { magicFormat }, set: setMagicFormat)) { label(of: feature) }
                        } else {
                            HStack(spacing: 0) {
                                label(of: feature)
                                Spacer(minLength: 0)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.leading, 16)
                    .padding(.trailing, 18)
                    .padding(.vertical, 16)
                    .overlay(alignment: .top) {
                        if index > 0 {
                            Palette.hairline.frame(height: 1).padding(.leading, 56)
                        }
                    }
                }
            }
            .setupCard()
            .padding(.top, 36)

            Spacer(minLength: 24)

            Button("Finish", action: finish)
                .buttonStyle(PrimaryButtonStyle())
                .padding(.bottom, SetupLayout.bottomInset + 44)
        }
    }

    private func setMagicFormat(_ on: Bool) {
        magicFormat = on
        analytics.track(.featureToggled(feature: .magicFormat, enabled: on))
    }

    private func label(of feature: Feature) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: feature.symbol)
                .font(.system(size: 21))
                .foregroundStyle(Palette.ink)
                .frame(width: 26, height: 26)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(feature.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text(feature.detail)
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.secondary)
            }
        }
    }
}
