import SwiftUI
import UIKit

/// The open-the-app recorder: it listens while the user goes back to the other app, and shows the
/// text when it is ready.
struct RecorderView: View {
    let recorder: RemoteRecorder
    @Environment(\.openURL) private var openURL
    /// The transcript that the user copied.
    @State private var copied: Transcript.ID?

    private var dictation: AppDictation { recorder.dictation }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(dictation.isBusy ? "Cancel" : "Close", action: recorder.close)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Palette.onPlate)
                    .padding(.horizontal, 16)
                    .frame(height: 44)
                    .background(.white.opacity(0.12), in: Capsule())
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            mainButton
                .padding(.horizontal, 20)

            hint
                .padding(.top, 18)
                .padding(.bottom, 8)
        }
        .background(Palette.plate.ignoresSafeArea())
        .sensoryFeedback(.success, trigger: copied) { _, now in now != nil }
    }

    @ViewBuilder
    private var content: some View {
        switch dictation.state {
        case .ready, .starting, .listening, .transcribing, .formatting:
            VStack(spacing: 30) {
                DictationField(stage: dictation.stage, voice: dictation.voice)
                    .frame(height: 220)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(dictation.status)
                        .fontWeight(.semibold)
                        .foregroundStyle(Palette.onPlate)
                    if case .listening(let since) = dictation.state {
                        Text(timerInterval: since...Date.distantFuture, countsDown: false)
                            .monospacedDigit()
                            .foregroundStyle(Palette.onPlateSecondary)
                    }
                }
                .font(.system(size: 20))
                .accessibilityElement(children: .combine)
            }
        case .done(let transcript):
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(transcript.text)
                        .font(.system(size: 28))
                        .tracking(-0.3)
                        .lineSpacing(8)
                        .foregroundStyle(Palette.onPlate)
                        .textSelection(.enabled)
                    Text("Saved to Transcripts.")
                        .font(.system(size: 17))
                        .foregroundStyle(Palette.onPlateSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 26)
            }
        case .failed(let failure):
            Text(failure.message)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Palette.onPlate)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
    }

    @ViewBuilder
    private var mainButton: some View {
        switch dictation.state {
        case .done(let transcript):
            let isCopied = copied == transcript.id
            Button {
                UIPasteboard.general.string = transcript.text
                copied = transcript.id
            } label: {
                Label(isCopied ? "Copied" : "Copy", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.onPlate)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(.white.opacity(0.12), in: Capsule())
                    .contentTransition(.symbolEffect(.replace))
            }
        case .failed(.microphoneDenied):
            Button {
                openURL(.settings)
            } label: {
                plateButtonLabel("Open Settings")
            }
        case .failed(.speechUnsupported):
            EmptyView()
        case .failed:
            Button {
                Task { await dictation.start(for: .keyboard) }
            } label: {
                plateButtonLabel("Try again")
            }
        case .ready, .starting, .listening, .transcribing, .formatting:
            Button(action: recorder.done) {
                plateButtonLabel("Done")
            }
            .disabled(!isListening)
        }
    }

    private func plateButtonLabel(_ title: LocalizedStringResource) -> some View {
        Text(title)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Palette.plate)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Palette.onPlate, in: Capsule())
    }

    private var hint: some View {
        VStack(spacing: 2) {
            Text(isDone ? "Go back to your app and tap Insert." : "Go back to your app and keep talking.")
            Text("Swipe right along the bottom edge.")
            Image(systemName: "arrow.right")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.onPlate)
                .padding(.top, 10)
                .accessibilityHidden(true)
        }
        .font(.system(size: 15))
        .foregroundStyle(Palette.onPlateSecondary)
        .multilineTextAlignment(.center)
        .opacity(showsHint ? 1 : 0)
    }

    private var isDone: Bool {
        if case .done = dictation.state { true } else { false }
    }

    private var isListening: Bool {
        if case .listening = dictation.state { true } else { false }
    }

    private var showsHint: Bool {
        isDone || isListening
    }
}
