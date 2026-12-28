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
/// and `<tag>.stages.txt` gets a footprint line at each bench stage, so a run that the system
/// stops still shows how far it got. Old files of the same tag are removed first.
func runBenchAndWrite(root: URL, tag: String, process: String) -> String {
    let start: [String: Any] = [
        "process": process,
        "availableMemoryAtStartBytes": os_proc_available_memory(),
        "footprintAtStartBytes": footprint().now,
    ]
    for suffix in ["start.json", "stages.txt", "json", "txt"] {
        try? FileManager.default.removeItem(at: root.appending(path: "\(tag).\(suffix)"))
    }
    let stages = root.appending(path: "\(tag).stages.txt")
    let summary: String
    do {
        try JSONSerialization.data(withJSONObject: start, options: [.prettyPrinted, .sortedKeys])
            .write(to: root.appending(path: "\(tag).start.json"))
        var (report, line) = try runBench(
            folder: root.appending(path: "model"),
            compiledFolder: root.appending(path: "compiled"),
            melFolder: root.appending(path: "mels"),
            sampleFolder: root.appending(path: "clips16k"),
            stage: { name in
                let now = footprint()
                let line = String(format: "%@ footprint %.1f MiB, peak %.1f MiB, available %.1f MiB\n", name,
                                  Double(now.now) / 1_048_576, Double(now.peak) / 1_048_576, Double(os_proc_available_memory()) / 1_048_576)
                append(line, to: stages)
            }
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

/// Appends `line` to `file`, which it creates when needed. A failed write loses only that line.
func append(_ line: String, to file: URL) {
    guard FileManager.default.fileExists(atPath: file.path) else {
        try? line.write(to: file, atomically: true, encoding: .utf8)
        return
    }
    guard let handle = try? FileHandle(forWritingTo: file) else { return }
    defer { try? handle.close() }
    guard (try? handle.seekToEnd()) != nil else { return }
    try? handle.write(contentsOf: Data(line.utf8))
}

func machine() -> String {
    var system = utsname()
    uname(&system)
    return withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
}
