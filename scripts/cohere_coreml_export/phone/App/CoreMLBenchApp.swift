import os
import SwiftUI

/// Runs bench/BenchCore.swift once per launch on the files in Documents (model, compiled,
/// mels, clips16k) and writes Documents/<tag>.json and <tag>.txt. The tag is the first
/// launch argument.
@main
struct CoreMLBenchApp: App {
    @State private var status = "Running"

    var body: some Scene {
        WindowGroup {
            Text(status)
                .padding()
                .task {
                    UIApplication.shared.isIdleTimerDisabled = true
                    status = await Self.run()
                }
        }
    }

    static func run() async -> String {
        let documents = URL.documentsDirectory
        let tag = ProcessInfo.processInfo.arguments.dropFirst().first ?? "run"
        let availableAtStart = os_proc_available_memory()
        let summary = await Task.detached(priority: .userInitiated) { () -> String in
            do {
                var (report, summary) = try runBench(
                    folder: documents.appending(path: "model"),
                    compiledFolder: documents.appending(path: "compiled"),
                    melFolder: documents.appending(path: "mels"),
                    sampleFolder: documents.appending(path: "clips16k")
                )
                report["availableMemoryAtStartBytes"] = availableAtStart
                report["availableMemoryAtEndBytes"] = os_proc_available_memory()
                report["machine"] = machine()
                report["system"] = ProcessInfo.processInfo.operatingSystemVersionString
                let json = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                try json.write(to: documents.appending(path: "\(tag).json"))
                return summary
            } catch {
                return "failed: \(error)"
            }
        }.value
        try? summary.write(to: documents.appending(path: "\(tag).txt"), atomically: true, encoding: .utf8)
        return summary
    }

    nonisolated static func machine() -> String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
