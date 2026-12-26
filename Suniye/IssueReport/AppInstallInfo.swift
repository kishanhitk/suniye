import AppKit
import Security

/// Where the running app is and how it is signed: the facts that decide which
/// copy of the app a permission grant such as Accessibility applies to.
struct AppInstallInfo: Codable, Equatable, Sendable {
    /// The running bundle, with the home folder shown as `~`.
    let bundlePath: String
    /// macOS runs a temporary copy from an AppTranslocation folder.
    let translocated: Bool
    /// The bundle has the `com.apple.quarantine` attribute.
    let quarantined: Bool
    /// The bundle is on a read-only volume, such as the mounted disk image.
    let readOnlyVolume: Bool
    /// Nil for ad-hoc signed or unsigned code.
    let signingTeam: String?
    let signatureValid: Bool
    /// Other bundles with the same bundle ID that Launch Services knows, with `~`.
    let otherCopies: [String]

    @concurrent
    static func read() async -> AppInstallInfo {
        let bundle = Bundle.main
        let bundleURL = bundle.bundleURL.standardizedFileURL
        let signature = runningCodeSignature()
        return AppInstallInfo(
            bundlePath: tildePath(bundleURL.path),
            translocated: bundleURL.pathComponents.contains("AppTranslocation"),
            quarantined: getxattr(bundleURL.path, "com.apple.quarantine", nil, 0, 0, 0) >= 0,
            readOnlyVolume: (try? bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false,
            signingTeam: signature.team,
            signatureValid: signature.valid,
            otherCopies: otherCopies(of: bundle, runningURL: bundleURL).map(tildePath)
        )
    }

    var logDescription: String {
        [
            "path=\(bundlePath)",
            "translocated=\(translocated)",
            "quarantined=\(quarantined)",
            "read_only_volume=\(readOnlyVolume)",
            "team=\(signingTeam ?? "none")",
            "signature_valid=\(signatureValid)",
            "other_copies=[\(otherCopies.joined(separator: ", "))]",
        ].joined(separator: " ")
    }

    private static func tildePath(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    /// `valid` covers the parts of the signature that establish the code's identity,
    /// not every resource file in the bundle.
    private static func runningCodeSignature() -> (team: String?, valid: Bool) {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else {
            return (nil, false)
        }
        let valid = SecCodeCheckValidity(code, [], nil) == errSecSuccess

        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
              let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess
        else {
            return (nil, valid)
        }
        let team = (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
        return (team, valid)
    }

    private static func otherCopies(of bundle: Bundle, runningURL: URL) -> [String] {
        guard let bundleIdentifier = bundle.bundleIdentifier else {
            return []
        }
        let runningPath = runningURL.resolvingSymlinksInPath().path
        return NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleIdentifier)
            .map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
            .filter { $0 != runningPath }
    }
}
