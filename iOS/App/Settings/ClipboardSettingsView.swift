import os
import SwiftUI

/// Clipboard history, and the iOS setting that lets the keyboard save copies without iOS's paste
/// prompt.
struct ClipboardSettingsView: View {
    private static let log = Logger(category: "clipboard")
    @AppStorage(.clipboardHistory) private var isOn: Bool
    @Environment(\.openURL) private var openURL
    @State private var confirmsTurnOff = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { isOn }, set: { on in
                    if on { isOn = true } else { turnOff() }
                })) {
                    Text("Clipboard history")
                    Text("Keeps what you copy for 1 hour. Pinned items stay.")
                }
            } footer: {
                Text("Needs Full Access. Copies that a password manager marks as secret are not saved.")
            }
            if isOn {
                Section {
                    Button("Paste settings") { openURL(.settings) }
                        .foregroundStyle(.primary)
                } footer: {
                    Text("Set Paste from Other Apps to Allow, so that iOS does not ask before each save.")
                }
            }
        }
        .navigationTitle("Clipboard history")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Turn off clipboard history?", isPresented: $confirmsTurnOff, titleVisibility: .visible) {
            Button("Turn off", role: .destructive) { turnOffNow() }
        } message: {
            Text("This deletes your pinned items.")
        }
    }

    /// Asks first when pinned items would go.
    private func turnOff() {
        let history = ClipboardStore().flatMap { try? $0.load() }
        if history?.pinned.isEmpty == false {
            confirmsTurnOff = true
        } else {
            turnOffNow()
        }
    }

    private func turnOffNow() {
        isOn = false
        do {
            try ClipboardStore()?.update { $0.removeClips() }
        } catch {
            Self.log.error("Could not delete the clipboard history: \(error, privacy: .public)")
        }
    }
}
