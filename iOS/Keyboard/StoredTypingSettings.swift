import SuniyeTyping

extension TypingSettings {
    static var stored: TypingSettings {
        TypingSettings(
            autoCapitalization: SharedSetting.autoCapitalization.isOn,
            autoCorrection: SharedSetting.autoCorrection.isOn,
            enablesCapsLock: SharedSetting.enablesCapsLock.isOn,
            smartPunctuation: SharedSetting.smartPunctuation.isOn,
            periodShortcut: SharedSetting.periodShortcut.isOn,
            predictiveText: SharedSetting.predictiveText.isOn,
            personalizedSuggestions: SharedSetting.personalizedSuggestions.isOn,
            deleteUndoesCorrection: SharedSetting.deleteUndoesCorrection.isOn
        )
    }
}
