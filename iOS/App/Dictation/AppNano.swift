import Foundation
import os

/// Core ML Nano in the app. The app has the memory that Nano needs, so Nano loads once it is
/// installed and stays loaded.
final class AppNano: NanoDecoding {
    private enum Phase {
        case absent
        case loading
        case ready
        case failed
    }

    private static let log = Logger(subsystem: "dev.suniye.ios", category: "nano")
    private let store: NanoStore
    private let release = NanoRelease.current
    private let worker = NanoWorker()
    private var phase = Phase.absent
    private var isDecoding = false

    init(store: NanoStore) {
        self.store = store
    }

    var wantsSamples: Bool { phase == .loading || phase == .ready }

    func admitDecode() -> NanoRefusal? {
        switch phase {
        case .absent: .absent
        case .loading: .loading
        case .failed: .aside
        case .ready: isDecoding ? .busy : nil
        }
    }

    /// Loads Nano when it is installed and not loaded yet.
    func load() {
        guard phase == .absent, store.isReady(release) else { return }
        phase = .loading
        let folder = store.folder(of: release)
        Task(priority: .utility) {
            let started = ContinuousClock.now
            do {
                try await worker.load(folder: folder)
                phase = .ready
                Self.log.notice("Nano loaded in \(ContinuousClock.now - started, privacy: .public)")
            } catch {
                phase = .failed
                Self.log.error("Nano load failed: \(error, privacy: .public)")
                await worker.unload()
            }
        }
    }

    func transcribe(_ samples: [Int16]) async throws -> String? {
        guard phase == .ready else { return nil }
        isDecoding = true
        defer { isDecoding = false }
        return try await worker.transcribe(samples)?.wholeText
    }
}
