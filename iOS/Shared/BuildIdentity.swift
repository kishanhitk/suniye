import Foundation

/// The IDs of this build of Suniye, as project.yml writes them into the Info.plist of the app and
/// of the keyboard. A Debug build, Suniye Preview, has its own IDs, so that it can be on the
/// iPhone together with the App Store app.
nonisolated enum BuildIdentity {
    /// The bundle ID of the app, also in the keyboard.
    static let appBundleIdentifier = infoValue("SuniyeAppBundleIdentifier")
    static let appGroup = infoValue("SuniyeAppGroup")
    /// The scheme of the URLs that open the app.
    static let urlScheme = infoValue("SuniyeURLScheme")

    private static func infoValue(_ key: String) -> String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else {
            preconditionFailure("Info.plist has no \(key)")
        }
        return value
    }
}
