import Foundation

/// Stable and Preview each have their own socket, skill and terminal command,
/// so the two apps never answer each other.
public enum ControlVariant: String, Sendable {
    case stable
    case preview

    /// The same rule as the app's `AppIdentity`.
    public init(bundleIdentifier: String) {
        self = bundleIdentifier == "dev.suniye.app.preview" || bundleIdentifier.hasSuffix(".preview") ? .preview : .stable
    }

    /// The skill folder name and the command name on PATH.
    public var commandName: String {
        switch self {
        case .stable:
            return "suniye"
        case .preview:
            return "suniye-preview"
        }
    }

    /// `~/Library/Application Support/Suniye/run`, which holds the socket and
    /// the owner lock. nil only when macOS reports no Application Support folder.
    public static func runDirectory(fileManager: FileManager = .default) -> URL? {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Suniye", isDirectory: true)
            .appendingPathComponent("run", isDirectory: true)
    }

    public func socketURL(in runDirectory: URL) -> URL {
        runDirectory.appendingPathComponent("\(rawValue).sock", isDirectory: false)
    }

    public func lockURL(in runDirectory: URL) -> URL {
        runDirectory.appendingPathComponent("\(rawValue).lock", isDirectory: false)
    }
}
