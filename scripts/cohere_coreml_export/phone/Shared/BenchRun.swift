import Foundation
import os

let appGroup = "group.dev.suniye.coremlbench"

/// The Documents folder in the app group container. devicectl copies files only into subfolders.
func sharedFolder() -> URL? {
    guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else {
        return nil
    }
    let folder = container.appending(path: "Documents")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

/// Runs the bench on the files in `root` (model, compiled, mels, clips16k) and writes
/// `<tag>.json`, then `<tag>.txt` with the summary line. `<tag>.start.json` is written first,
/// so a run that the system stops still leaves the memory that was available.
func runBenchAndWrite(root: URL, tag: String, process: String) -> String {
    let start: [String: Any] = [
        "process": process,
        "availableMemoryAtStartBytes": os_proc_available_memory(),
        "footprintAtStartBytes": footprint().now,
    ]
    let summary: String
    do {
        try JSONSerialization.data(withJSONObject: start, options: [.prettyPrinted, .sortedKeys])
            .write(to: root.appending(path: "\(tag).start.json"))
        var (report, line) = try runBench(
            folder: root.appending(path: "model"),
            compiledFolder: root.appending(path: "compiled"),
            melFolder: root.appending(path: "mels"),
            sampleFolder: root.appending(path: "clips16k")
        )
        report.merge(start) { current, _ in current }
        report["availableMemoryAtEndBytes"] = os_proc_available_memory()
        report["machine"] = machine()
        report["system"] = ProcessInfo.processInfo.operatingSystemVersionString
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: root.appending(path: "\(tag).json"))
        summary = line
    } catch {
        summary = "failed: \(error)"
    }
    try? summary.write(to: root.appending(path: "\(tag).txt"), atomically: true, encoding: .utf8)
    return summary
}

func machine() -> String {
    var system = utsname()
    uname(&system)
    return withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
}
