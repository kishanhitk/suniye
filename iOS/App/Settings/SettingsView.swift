import SuniyeAnalytics
import SwiftUI
import UIKit

struct SettingsView: View {
    let library: TranscriptLibrary
    let installer: NanoInstaller?
    @Environment(\.openURL) private var openURL
    @Environment(\.analytics) private var analytics
    @AppStorage(.magicFormat) private var magicFormat: Bool
    @AppStorage(.clipboardHistory) private var clipboardHistory: Bool
    @State private var sharesAnalytics = AnalyticsStorage.store?.isEnabled ?? true
    @State private var confirmsDeleteAll = false

    var body: some View {
        Form {
            Section {
                NavigationLink("Typing") {
                    TypingSettingsView()
                }
                NavigationLink {
                    ClipboardSettingsView()
                } label: {
                    LabeledContent("Clipboard history", value: clipboardHistory ? String(localized: "On") : String(localized: "Off"))
                }
                Button("Keyboard settings") { openURL(.settings) }
                .foregroundStyle(.primary)
            } footer: {
                Text("Full Access lets Suniye use the microphone in other apps.")
            }

            if let installer {
                SpeechModelSection(installer: installer)
            }

            Section {
                let available = MagicFormat.isAvailable
                Toggle(isOn: Binding(get: { magicFormat && available }, set: setMagicFormat)) {
                    Text("Magic Format")
                    Text("Corrects and formats your text before it’s inserted.")
                }
                .disabled(!available)
            } footer: {
                Text("Needs Apple Intelligence.")
            }

            Section {
                Button("Delete all transcripts", role: .destructive) {
                    confirmsDeleteAll = true
                }
                .disabled(library.transcripts.isEmpty)
            }

            Section {
                Toggle("Share anonymous analytics", isOn: $sharesAnalytics)
                    .onChange(of: sharesAnalytics) { _, on in analytics.setEnabled(on) }
            }

            Section {
                LabeledContent("Version", value: Self.version)
                NavigationLink("Licenses") {
                    LicensesView()
                }
                Link("Privacy policy", destination: .privacyPolicy)
                    .foregroundStyle(.primary)
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete all transcripts?", isPresented: $confirmsDeleteAll, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) { library.deleteAll() }
        } message: {
            Text("This can’t be undone.")
        }
    }

    private func setMagicFormat(_ on: Bool) {
        magicFormat = on
        analytics.track(.featureToggled(feature: .magicFormat, enabled: on))
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "\(short) (\(build))"
    }
}

/// The on-device speech model that the keyboard runs, and its download.
private struct SpeechModelSection: View {
    let installer: NanoInstaller

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Speech model")
                    Spacer(minLength: 8)
                    if let value {
                        Text(value)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if case .downloading(let fraction) = installer.state {
                    ProgressView(value: fraction)
                        .tint(Palette.primary)
                        .padding(.top, 6)
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
            if let retry {
                Button(retry) {
                    Task { await installer.start() }
                }
            }
        } footer: {
            if installer.state != .ready {
                Text("Apple Speech works until it’s ready.")
            }
        }
    }

    private var detail: LocalizedStringResource {
        switch installer.state {
        case .ready: "Cohere Transcribe 2 Nano"
        case .downloading: "Downloading Cohere Transcribe 2 Nano"
        case .paused(_, .noWiFi): "Waiting for Wi-Fi"
        case .paused(_, .lowDataMode): "Paused by Low Data Mode"
        case .preparing: "Getting ready…"
        case .failed(.storage(let bytes)): "Free up \(bytes.formatted(.byteCount(style: .file))) to download it."
        case .failed(.download): "The download did not finish."
        case .failed(.install): "It did not install."
        }
    }

    private var value: String? {
        switch installer.state {
        case .downloading(let fraction), .paused(let fraction, _):
            fraction.formatted(.percent.precision(.fractionLength(0)))
        case .preparing, .ready, .failed:
            nil
        }
    }

    private var retry: LocalizedStringResource? {
        switch installer.state {
        case .failed(let failure): failure.retry
        case .downloading, .paused, .preparing, .ready: nil
        }
    }
}

private struct LicensesView: View {
    var body: some View {
        List {
            NavigationLink("Cohere Transcribe 2 Nano") {
                LicenseText(
                    title: "Cohere Transcribe 2 Nano",
                    notice: "Suniye’s int8 Core ML conversion of CohereLabs/cohere-transcribe-2.0-nano. Licensed under the Apache License 2.0.",
                    file: "Apache-2.0"
                )
            }
            NavigationLink("Dot wave") {
                LicenseText(
                    title: "Dot wave",
                    notice: "Parts of the listening wave are adapted from code under the MIT License.",
                    file: "MIT"
                )
            }
            NavigationLink("Unicode emoji data") {
                LicenseText(
                    title: "Unicode emoji data",
                    notice: "Unicode emoji data 16.0 and the CLDR 49 English emoji annotations, used for the emoji keyboard and its search.",
                    file: "Unicode-3.0"
                )
            }
        }
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenseText: View {
    let title: LocalizedStringResource
    let notice: LocalizedStringResource
    let file: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(notice)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .navigationTitle(Text(title))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var text: String {
        Bundle.main.url(forResource: file, withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }
}

extension URL {
    /// Suniye's page in the Settings app.
    static let settings = URL(string: UIApplication.openSettingsURLString)!
    static let privacyPolicy = URL(string: "https://suniye.app/privacy/ios")!
}
