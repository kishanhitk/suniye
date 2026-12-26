import Foundation

/// Files that iOS ships and the keyboard reads: Apple's keycap font, currency keys and long-press lists.
enum SystemFiles {
    /// The system's root folder. In the simulator, the simulator's system, not the Mac's.
    static let root: String = {
        #if targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        #else
        ""
        #endif
    }()

    /// Apple's symbols that the public set lacks, such as the emoji key's grinning face.
    static let privateSymbols = Bundle(path: root + "/System/Library/CoreServices/CoreGlyphsPrivate.bundle")
}
