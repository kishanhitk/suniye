import AVFAudio
import SwiftUI

/// Setup: allow the microphone, get the speech model, and add the Suniye keyboard with Full
/// Access in Settings.
struct KeyboardSetupView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var microphone = AVAudioApplication.shared.recordPermission
    @State private var speech = SpeechSetup.checking

    private let steps: [LocalizedStringResource] = ["Tap Keyboards", "Turn on Suniye", "Turn on Allow Full Access"]

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Text("Dictate anywhere")
                    .font(.system(size: 28, weight: .semibold))
                    .tracking(-0.5)
                    .foregroundStyle(Palette.ink)
                Text("Add the Suniye keyboard in Settings.")
                    .font(.system(size: 17))
                    .foregroundStyle(Palette.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.top, 50)

            VStack(spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(spacing: 12) {
                        Text("\(index + 1)")
                            .font(.system(size: 15, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Palette.ink)
                            .frame(width: 28, height: 28)
                            .background(Palette.badge, in: Circle())
                            .accessibilityHidden(true)
                        Text(step)
                            .font(.system(size: 17))
                            .foregroundStyle(Palette.ink)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 56)
                    .overlay(alignment: .top) {
                        if index > 0 {
                            Palette.hairline.frame(height: 1).padding(.leading, 56)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.05), radius: 5, y: 4)
            .padding(.top, 34)

            Text("Full Access lets Suniye use the microphone in other apps.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.top, 12)

            if let note = speech.note ?? microphoneNote {
                Text(note)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }

            Spacer(minLength: 24)

            Button(setUpTitle, action: setUp)
                .buttonStyle(PrimaryButtonStyle())
                .padding(.bottom, 8)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
        .task { speech = await SpeechSetup.run() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            microphone = AVAudioApplication.shared.recordPermission
            if speech == .failed {
                speech = .checking
                Task { speech = await SpeechSetup.run() }
            }
        }
    }

    private var setUpTitle: LocalizedStringResource {
        microphone == .undetermined ? "Allow Microphone" : "Open Settings"
    }

    private func setUp() {
        if microphone == .undetermined {
            Task {
                await AVAudioApplication.requestRecordPermission()
                microphone = AVAudioApplication.shared.recordPermission
            }
        } else if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }

    private var microphoneNote: LocalizedStringResource? {
        microphone == .denied ? "Turn on Microphone in Settings › Apps › Suniye." : nil
    }
}

/// The English speech model that the keyboard uses, downloaded once.
private enum SpeechSetup {
    case checking
    case ready
    case unsupported
    case failed

    var note: LocalizedStringResource? {
        switch self {
        case .checking, .ready: nil
        case .unsupported: "This iPhone has no English speech model for dictation."
        case .failed: "The English speech model did not download. Check the connection and open Suniye again."
        }
    }

    static func run() async -> SpeechSetup {
        guard let model = await SpeechModel.make() else { return .unsupported }
        if await model.isInstalled { return .ready }
        do {
            try await model.install()
            return .ready
        } catch {
            return .failed
        }
    }
}
