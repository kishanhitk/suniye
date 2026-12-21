import AppKit
import XCTest
@testable import Suniye

/// Opt-in measurement of the snapshot work of a recording. It skips unless
/// SUNIYE_SNAPSHOT_COST=1.
///
/// It runs the real snapshot loop with the real text recognition, HEIC
/// writes and comparisons, at the real 10 s interval, for
/// SUNIYE_SNAPSHOT_COST_MINUTES (30 by default) with snapshots on, then as
/// long with them off. It prints the average CPU of the process, its energy
/// impact (`top -stats power`) and its memory for each. Each capture is a
/// 1920 × 1080 slide, a new one each minute, made in memory: the window
/// capture itself is not in the numbers, and no window of the Mac is read.
final class MeetingSnapshotCostTests: XCTestCase {
    private struct Leg {
        let seconds: Double
        let cpuPercent: Double
        let power: Double
        let startMegabytes: Double
        let endMegabytes: Double
        let captures: Int
        let reads: Int
        let emptyReads: Int
        let saved: Int
        let readSeconds: [Double]
    }

    private struct MeasureError: Error, CustomStringConvertible {
        let description: String
    }

    private static let environment = ProcessInfo.processInfo.environment

    @MainActor
    func testMeasureSnapshotCost() async throws {
        guard Self.environment["SUNIYE_SNAPSHOT_COST"] == "1" else {
            throw XCTSkip("Set SUNIYE_SNAPSHOT_COST=1")
        }
        let minutes = Int(Self.environment["SUNIYE_SNAPSHOT_COST_MINUTES"] ?? "") ?? 30
        XCTAssertGreaterThanOrEqual(minutes, 2, "a leg needs whole minutes for the power samples")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-cost-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootDirectory: root)

        let logStart = (try? Data(contentsOf: AppLogger.shared.logFileURL).count) ?? 0
        let on = try await measure(minutes: minutes, takes: true, store: store)
        let off = try await measure(minutes: minutes, takes: false, store: store)
        let failures = Self.recognitionFailures(after: logStart)

        for (name, leg) in [("on", on), ("off", off)] {
            print(String(
                format: "snapshot-cost: %@ %.1f min: CPU %.2f%%, power %.2f, memory %.0f -> %.0f MB, %d captures, %d text reads (%d empty), %d saved",
                name, leg.seconds / 60, leg.cpuPercent, leg.power, leg.startMegabytes, leg.endMegabytes, leg.captures, leg.reads, leg.emptyReads, leg.saved
            ))
        }
        let later = on.readSeconds.dropFirst().sorted()
        print(String(
            format: "snapshot-cost: text recognition: first %.1f s, later median %.0f ms, max %.0f ms; %d succeeded, %d empty",
            on.readSeconds.first ?? 0, (later.isEmpty ? 0 : later[later.count / 2]) * 1000, (later.last ?? 0) * 1000,
            on.reads - on.emptyReads, on.emptyReads
        ))
        print("snapshot-cost: recognition failures: \(failures.isEmpty ? "none" : failures.map { "\($0.value) × \($0.key)" }.sorted().joined(separator: "; "))")
        XCTAssertGreaterThanOrEqual(on.saved, minutes - 1, "each minute shows a new slide, so each minute keeps one snapshot")
        XCTAssertLessThanOrEqual(on.emptyReads, 2, "only the first reads, while macOS loads the text model, may come back empty")
        XCTAssertEqual(off.captures, 0)
    }

    /// The loop, its last text recognition and `top` end before the leg
    /// returns or throws, so nothing of one leg runs in the next.
    @MainActor
    private func measure(minutes: Int, takes: Bool, store: MeetingStore) async throws -> Leg {
        let record = MeetingRecord(title: "Cost", startedAt: Date(), tracks: [.you, .them], status: .recording, templateID: "general")
        try await store.create(record)
        let screen = SlideScreen()
        var saved = 0
        let started = Date()
        let taker = MeetingSnapshotTaker(
            meetingID: record.id,
            app: MeetingCallApp(name: "Zoom", bundleID: MeetingSnapshotRule.zoomBundleID, isBrowser: false),
            screen: screen,
            store: store,
            interval: .seconds(10),
            moment: {
                takes ? MeetingSnapshotTaker.Moment(position: Int(Date().timeIntervalSince(started)) * MeetingAudioFormat.sampleRate, pauses: 0) : nil
            },
            saved: { saved += 1 }
        )
        let startMegabytes = try Self.footprintMegabytes()
        let power = try PowerSampler(minutes: minutes)
        let startCPU = Self.cpuSeconds()
        taker.start()
        var slept: Error?
        do {
            try await Task.sleep(for: .seconds(minutes * 60))
        } catch {
            slept = error
        }
        taker.cancel()
        await taker.finish()
        while screen.isReading {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let cpu = Self.cpuSeconds() - startCPU
        let seconds = Date().timeIntervalSince(started)
        if let slept {
            await power.stop()
            throw slept
        }
        return Leg(
            seconds: seconds,
            cpuPercent: cpu / seconds * 100,
            power: try await power.average(),
            startMegabytes: startMegabytes,
            endMegabytes: try Self.footprintMegabytes(),
            captures: screen.captures,
            reads: screen.reads,
            emptyReads: screen.emptyReads,
            saved: saved,
            readSeconds: screen.readSeconds
        )
    }

    /// The failed text recognitions that the app logged after `offset`, by
    /// error domain and code.
    private static func recognitionFailures(after offset: Int) -> [String: Int] {
        guard let data = try? Data(contentsOf: AppLogger.shared.logFileURL), data.count > offset else { return [:] }
        let marker = "snapshot text not read "
        var counts: [String: Int] = [:]
        for line in String(decoding: data[offset...], as: UTF8.self).split(separator: "\n") {
            guard let range = line.range(of: marker) else { continue }
            counts[String(line[range.upperBound...]), default: 0] += 1
        }
        return counts
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    private static func footprintMegabytes() throws -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { throw MeasureError(description: "task_info failed: \(result)") }
        return Double(info.phys_footprint) / 1_048_576
    }

    /// `top` samples the energy impact of this process once a minute while
    /// a leg runs. Its output is read as it comes, so a full pipe cannot
    /// stop `top`. The first sample is always 0, so it does not count.
    private final class PowerSampler {
        private let process = Process()
        private let reading: Task<Data, Never>
        private let minutes: Int

        init(minutes: Int) throws {
            self.minutes = minutes
            let output = Pipe()
            let samples = minutes + 1
            process.executableURL = URL(fileURLWithPath: "/usr/bin/top")
            process.arguments = ["-l", String(samples), "-s", "60", "-pid", String(ProcessInfo.processInfo.processIdentifier), "-stats", "pid,power"]
            process.standardOutput = output
            let handle = output.fileHandleForReading
            reading = Task.detached { handle.readDataToEndOfFile() }
            try process.run()
        }

        func stop() async {
            process.terminate()
            _ = await reading.value
            process.waitUntilExit()
        }

        func average() async throws -> Double {
            let text = String(decoding: await reading.value, as: UTF8.self)
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw MeasureError(description: "top ended with \(process.terminationStatus)") }
            let pid = String(ProcessInfo.processInfo.processIdentifier)
            let samples = text.split(separator: "\n").compactMap { line -> Double? in
                let columns = line.split(separator: " ")
                guard columns.count == 2, columns[0] == pid else { return nil }
                return Double(columns[1])
            }.dropFirst()
            guard samples.count == minutes else { throw MeasureError(description: "top gave \(samples.count) power samples, not \(minutes)") }
            return samples.reduce(0, +) / Double(samples.count)
        }
    }
}

/// One Zoom call window that shows a 1920 × 1080 slide of 40 words or more,
/// a new one each minute, read by the real text recognition.
@MainActor
private final class SlideScreen: MeetingScreenCapturing {
    private let recognizer = ScreenCaptureKitWindows()
    private let started = Date()
    private(set) var captures = 0
    private(set) var reads = 0
    private(set) var emptyReads = 0
    private(set) var isReading = false
    private(set) var readSeconds: [Double] = []

    private static let teams = ["mobile", "web", "billing", "support", "design", "finance", "marketing", "platform", "security", "data"]
    private static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    func hasAccess() -> Bool {
        true
    }

    func requestAccess() {}

    func windows() async throws -> [MeetingWindow] {
        [MeetingWindow(id: 1, bundleID: MeetingSnapshotRule.zoomBundleID, title: "Zoom Meeting", layer: 0, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isOnScreen: true)]
    }

    func capture(_ windowID: UInt32, maxSize: Int) async throws -> CGImage? {
        captures += 1
        return Self.slide(minute: Int(Date().timeIntervalSince(started) / 60))
    }

    func text(in image: CGImage) async -> String {
        isReading = true
        defer { isReading = false }
        let started = ContinuousClock.now
        let text = await recognizer.text(in: image)
        guard !Task.isCancelled else { return text }
        let elapsed = ContinuousClock.now - started
        readSeconds.append(Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
        reads += 1
        emptyReads += text.isEmpty ? 1 : 0
        return text
    }

    private static func slide(minute: Int) -> CGImage? {
        let team = teams[minute % teams.count]
        let text = """
            Slide \(minute + 1): \(team) review. The \(team) team ships release \(minute + 2) in \(months[minute % months.count]) after the load test passes. \
            The budget for the quarter is \((minute + 3) * 1_250) dollars. Hiring adds \(minute % 4 + 1) engineers in Berlin and London. \
            Open risks: vendor contract \(minute + 10), the migration window, and the support rota for the night shift.
            """
        let width = 1920, height = 1080
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black])
            .draw(in: NSRect(x: 80, y: 80, width: width - 160, height: height - 160))
        NSGraphicsContext.current = nil
        return context.makeImage()
    }
}
