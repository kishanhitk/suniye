import SwiftUI

/// The keyboard's typing settings, in the order of the iOS keyboard settings.
struct TypingSettingsView: View {
    @AppStorage(SharedSetting.numberRow) private var numberRow: Bool
    @State private var confirmsReset = false

    var body: some View {
        Form {
            Section {
                NavigationLink("Keyboard height") {
                    KeyboardHeightView()
                }
            }
            Section {
                SettingToggle("Character preview", .characterPreview)
                SettingToggle("Haptic feedback", .keyHaptics)
                SettingToggle("Number row", .numberRow)
                if !numberRow {
                    SettingToggle("Long-press for numbers", .topRowNumbers)
                }
            }
            Section {
                SettingToggle("Auto-capitalization", .autoCapitalization)
                SettingToggle("Auto-correction", .autoCorrection)
                SettingToggle("Delete undoes auto-correction", .deleteUndoesCorrection)
                SettingToggle("Enable caps lock", .enablesCapsLock)
                SettingToggle("Smart punctuation", .smartPunctuation)
                SettingToggle("“.” shortcut", .periodShortcut)
            } footer: {
                Text("Double-tapping the space bar inserts a period followed by a space.")
            }
            Section {
                SettingToggle("Predictive text", .predictiveText)
            }
            Section {
                SettingToggle("Personalized suggestions", .personalizedSuggestions)
                Button("Reset learned words", role: .destructive) {
                    confirmsReset = true
                }
                .confirmationDialog("Reset learned words?", isPresented: $confirmsReset, titleVisibility: .visible) {
                    Button("Reset", role: .destructive) {
                        LearnedWordsReset.request(in: AppGroup.defaults)
                    }
                } message: {
                    Text("The keyboard forgets the words it learned and the suggestions you removed.")
                }
            } footer: {
                Text("Learned words stay on this iPhone. Hold a suggestion to remove it.")
            }
        }
        .navigationTitle("Typing")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SettingToggle: View {
    let title: LocalizedStringKey
    @AppStorage private var isOn: Bool

    init(_ title: LocalizedStringKey, _ setting: SharedSetting) {
        self.title = title
        _isOn = AppStorage(setting)
    }

    var body: some View {
        Toggle(title, isOn: $isOn)
    }
}
