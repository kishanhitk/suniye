import Foundation

enum FreeDiskSpace {
    /// The free bytes now of the volume that holds `url`, nil when macOS
    /// gives no figure. The figure for important use also counts the files
    /// that macOS can delete, but it is 0 on a disk with room when the macOS
    /// service that counts them does not answer. So the larger figure counts.
    static func bytes(at url: URL) -> Int64? {
        // A URL keeps the figures of its first reading.
        var url = url
        url.removeAllCachedResourceValues()
        let important = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        let plain = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity.map(Int64.init)
        AppLogger.shared.log(.info, "free disk space important=\(important.map(String.init) ?? "unknown") plain=\(plain.map(String.init) ?? "unknown")")
        return [important, plain].compactMap { $0 }.max()
    }
}
