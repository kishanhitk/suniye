import Foundation

enum FreeDiskSpace {
    /// The larger of the two figures that macOS gives for the volume of
    /// `url`, nil when it gives none. The figure for important use counts the
    /// files that macOS can delete too, but it can be 0 on a disk with room:
    /// on a disk image, or when the app cannot reach the service that counts
    /// these files.
    static func bytes(at url: URL) -> Int64? {
        // A URL can keep the figures of an earlier reading.
        var url = url
        url.removeAllCachedResourceValues()
        let important = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        let plain = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity.map(Int64.init)
        AppLogger.shared.log(.info, "free disk space important=\(important.map(String.init) ?? "unknown") plain=\(plain.map(String.init) ?? "unknown")")
        return [important, plain].compactMap { $0 }.max()
    }
}
