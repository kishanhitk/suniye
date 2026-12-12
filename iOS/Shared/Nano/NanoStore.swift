import Foundation

/// The Core ML Nano releases in the App Group container that the app and the keyboard share.
/// Only the app writes here. A release folder that has the ready marker never changes again.
nonisolated struct NanoStore: Sendable {
    static let appGroup = "group.dev.suniye.ios"
    /// Goes into a release folder before the rename that makes the folder visible, so a folder
    /// that has it is complete.
    static let readyMarker = "ready"
    /// The model packages of a release, and their compiled models in `compiledFolder(in:)`.
    static let encoderName = "CohereNanoEncoder"
    static let decoderName = "CohereNanoDecoder"
    static let tokensFile = "tokens.txt"

    let container: URL
    let models: URL

    /// Nil when the build has no App Group.
    init?() {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroup) else {
            return nil
        }
        self.container = container
        models = container.appending(path: "Library/Application Support/Models", directoryHint: .isDirectory)
    }

    func folder(of release: NanoRelease) -> URL {
        models.appending(path: release.id, directoryHint: .isDirectory)
    }

    func isReady(_ release: NanoRelease) -> Bool {
        FileManager.default.fileExists(atPath: folder(of: release).appending(path: Self.readyMarker).path(percentEncoded: false))
    }

    static func compiledFolder(in release: URL) -> URL {
        release.appending(path: "compiled", directoryHint: .isDirectory)
    }

    static func compiledModel(_ name: String, in compiledFolder: URL) -> URL {
        compiledFolder.appending(path: name + ".mlmodelc", directoryHint: .isDirectory)
    }
}
