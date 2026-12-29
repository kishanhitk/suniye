import SwiftUI

extension AppStorage where Value == Bool {
    /// A setting in the App Group, where the keyboard reads it.
    init(_ setting: SharedSetting) {
        self.init(wrappedValue: setting.defaultValue, setting.rawValue, store: AppGroup.defaults)
    }
}
