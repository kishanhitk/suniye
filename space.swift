import Foundation
let url = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
let values = try! url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForOpportunisticUsageKey, .volumeTotalCapacityKey])
func gb(_ bytes: Int64?) -> String { bytes.map { String(format: "%.1f GB", Double($0) / 1e9) } ?? "none" }
print("important \(gb(values.volumeAvailableCapacityForImportantUsage)), plain \(gb(values.volumeAvailableCapacity.map(Int64.init))), opportunistic \(gb(values.volumeAvailableCapacityForOpportunisticUsage)), total \(gb(values.volumeTotalCapacity.map(Int64.init)))")
