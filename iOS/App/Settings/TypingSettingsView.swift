import SwiftUI

/// The keyboard's typing settings, in the order of the iOS keyboard settings.
struct TypingSettingsView: View {
    var body: some View {
        Form {
            Section {
                SettingToggle("Character preview", .characterPreview)
                SettingToggle("Haptic feedback", .keyHaptics)
                SettingToggle("Long-press for numbers", .topRowNumbers)
            }
            Section {
                SettingToggle("Auto-capitalization", .autoCapitalization)
                SettingToggle("Auto-correction", .autoCorrection)
                SettingToggle("Enable caps lock", .enablesCapsLock)
                SettingToggle("Smart punctuation", .smartPunctuation)
                SettingToggle("“.” shortcut", .periodShortcut)
            } footer: {
                Text("Double-tapping the space bar inserts a period followed by a space.")
            }
            Section {
                SettingToggle("Predictive text", .predictiveText)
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
