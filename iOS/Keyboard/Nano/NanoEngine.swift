import Foundation
import MachO
import os

/// Core ML Nano in the keyboard process. It loads the model when the keyboard appears, gates
/// loads and decodes on free memory, counts the processes of this build that ended while Nano was
/// in memory, and runs one load or decode at a time off the main actor.
final class NanoEngine {
    /// One for the keyboard process: a view controller of the keyboard can come and go while the
    /// model stays loaded. Nil when the keyboard cannot reach the App Group container, or its
    /// image has no UUID.
    static let shared = NanoEngine()

    enum Phase: Equatable {
        case absent
        case loading
        case ready
        /// A load or decode failed in this process with no memory warning or cancel before it, or
        /// two processes of this build ended while Nano was in memory.
        case aside
    }

    /// Why Nano does not decode a dictation.
    enum Refusal: CustomStringConvertible {
        case absent
        case loading
        case aside
        case busy
        case memory(available: Int)

        var description: String {
            switch self {
            case .absent: "not loaded"
            case .loading: "loading"
            case .aside: "set aside"
            case .busy: "a decode runs"
            case .memory(let available): "\(available >> 20) MiB free"
            }
        }
    }

    private(set) var phase = Phase.absent

    private static let log = Logger(subsystem: "dev.suniye.ios.keyboard", category: "nano")
    /// Free memory that a load needs: the first Neural Engine compile holds the most, and the
    /// keyboard must stay usable at that peak.
    private static let loadNeed = 50 << 20
    /// Free memory that a decode needs with Nano loaded: the largest decode, and the rows of four
    /// beams that share no tokens.
    private static let decodeNeed = 24 << 20
    private static let strikeLimit = 2
    /// The build and its count of strikes, one build at a time.
    private static let strikesKey = "nanoStrikes"

    private let store: NanoStore
    private let release = NanoRelease.current
    private let worker = NanoWorker()
    private let defaults: UserDefaults
    /// The UUID of the image that holds this code. Development builds all have the same bundle
    /// version, and Debug builds the same stub executable.
    private let build: String
    /// Holds `build` while the keyboard is visible and Nano holds memory. A process of the same
    /// build that finds it at its start knows that the last one ended that way.
    private let marker: URL
    private var isVisible = false {
        didSet { syncMarker() }
    }
    /// From the start of a load until the worker lets go of the model.
    private var holdsMemory = false {
        didSet { syncMarker() }
    }
    private var isDecoding = false
    /// A memory warning came during the load.
    private var dropsLoad = false

    private init?() {
        guard let store = NanoStore(), let defaults = UserDefaults(suiteName: NanoStore.appGroup),
              let build = Self.imageUUID()
        else { return nil }
        self.store = store
        self.defaults = defaults
        self.build = build
        marker = store.container.appending(path: "Library/nano-work")
        if let markedBuild = try? String(contentsOf: marker, encoding: .utf8) {
            try? FileManager.default.removeItem(at: marker)
            if markedBuild == build {
                Self.log.error("The last keyboard process ended while Nano was in memory")
                strike()
            }
        }
        if strikes >= Self.strikeLimit {
            phase = .aside
        }
    }

    /// Samples are worth keeping: Nano can be ready when the dictation stops.
    var wantsSamples: Bool { phase == .loading || phase == .ready }

    /// Why Nano cannot decode now, or nil when it can.
    var refusal: Refusal? {
        switch phase {
        case .absent: return .absent
        case .loading: return .loading
        case .aside: return .aside
        case .ready:
            if isDecoding { return .busy }
            let available = os_proc_available_memory()
            return available < Self.decodeNeed ? .memory(available: available) : nil
        }
    }

    /// Nil when Nano can decode now, or why not. A refusal for memory also unloads Nano, so that
    /// Apple Speech has the memory.
    func admitDecode() -> Refusal? {
        let refusal = refusal
        if case .memory = refusal {
            unload()
        }
        return refusal
    }

    func keyboardAppeared() {
        isVisible = true
        load()
    }

    /// The system can end a hidden keyboard at any time, and that is no fault of Nano's.
    func keyboardWillHide() {
        isVisible = false
    }

    /// Nano lets go of its memory, after a memory warning or when a decode does not fit. It loads
    /// again when the keyboard next appears. A decode that runs ends first.
    func unload() {
        switch phase {
        case .loading:
            dropsLoad = true
        case .ready:
            phase = .absent
            Task { await letGo() }
        case .absent, .aside:
            break
        }
    }

    /// The text of one clip of up to `NanoModel.maxSamples` at 16 kHz. Nil when Nano is no longer
    /// loaded, or when the loop rule had to cut the clip in halves and can have dropped one.
    /// Throws `CancellationError` when the calling task is cancelled.
    func transcribe(_ samples: [Int16]) async throws -> String? {
        guard phase == .ready else { return nil }
        isDecoding = true
        defer { isDecoding = false }
        let started = ContinuousClock.now
        let decoded: CohereLoopRule.Decoded?
        do {
            decoded = try await worker.transcribe(samples)
        } catch {
            if error is CancellationError || Task.isCancelled {
                throw error
            }
            Self.log.error("Nano decode failed: \(error, privacy: .public)")
            setAside()
            await letGo()
            throw error
        }
        guard let decoded else { return nil }
        let search = switch decoded.search {
        case .greedy: "greedy"
        case .beams: "beams"
        case .halves: "halves"
        }
        let seconds = Double(samples.count) / Double(CohereTranscribe.sampleRate)
        Self.log.notice("Nano decoded \(seconds, format: .fixed(precision: 1)) s in \(ContinuousClock.now - started, privacy: .public): \(search, privacy: .public), \(decoded.tokens) tokens, \(os_proc_available_memory() >> 20) MiB free")
        if case .halves = decoded.search {
            return nil
        }
        return decoded.text
    }

    /// Loads Nano, then runs one decode of silence so that the first dictation is not slow.
    private func load() {
        guard phase == .absent, store.isReady(release) else { return }
        let available = os_proc_available_memory()
        guard available >= Self.loadNeed else {
            Self.log.notice("Nano load waits: \(available >> 20) MiB free")
            return
        }
        phase = .loading
        dropsLoad = false
        holdsMemory = true
        let folder = store.folder(of: release)
        Task(priority: .utility) {
            let started = ContinuousClock.now
            do {
                try await worker.load(folder: folder)
            } catch {
                Self.log.error("Nano load failed: \(error, privacy: .public)")
                if dropsLoad {
                    phase = .absent
                } else {
                    setAside()
                }
                await letGo()
                return
            }
            Self.log.notice("Nano loaded in \(ContinuousClock.now - started, privacy: .public), \(os_proc_available_memory() >> 20) MiB free")
            if dropsLoad {
                phase = .absent
                await letGo()
            } else {
                phase = .ready
            }
        }
    }

    private func setAside() {
        strike()
        phase = .aside
    }

    /// Frees the model, and then the marker, unless a load started in the meantime.
    private func letGo() async {
        await worker.unload()
        holdsMemory = phase == .loading || phase == .ready
    }

    private var strikes: Int {
        (defaults.dictionary(forKey: Self.strikesKey) as? [String: Int])?[build] ?? 0
    }

    private func strike() {
        let strikes = strikes + 1
        defaults.set([build: strikes], forKey: Self.strikesKey)
        Self.log.error("Nano strike \(strikes) of \(Self.strikeLimit)")
    }

    private func syncMarker() {
        guard isVisible, holdsMemory else {
            try? FileManager.default.removeItem(at: marker)
            return
        }
        do {
            try Data(build.utf8).write(to: marker)
        } catch {
            Self.log.error("No Nano marker: \(error, privacy: .public)")
        }
    }

    /// The UUID of the image that holds this code: in a Debug build the debug dylib, not the
    /// executable.
    private static func imageUUID() -> String? {
        let image = #dsohandle
        let header = image.assumingMemoryBound(to: mach_header_64.self).pointee
        var command = image.advanced(by: MemoryLayout<mach_header_64>.size)
        for _ in 0 ..< header.ncmds {
            let load = command.load(as: load_command.self)
            if load.cmd == LC_UUID {
                return UUID(uuid: command.load(as: uuid_command.self).uuid).uuidString
            }
            command += Int(load.cmdsize)
        }
        log.error("The keyboard's image has no UUID")
        return nil
    }
}

/// Holds the model on its own serial queue, so that a load of minutes or a decode of seconds
/// never holds a thread of the shared pool.
private actor NanoWorker {
    private let queue = DispatchSerialQueue(label: "dev.suniye.ios.keyboard.nano")
    private var model: NanoModel?

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    func load(folder: URL) throws {
        let model = try NanoModel(folder: folder, compiled: NanoStore.compiledFolder(in: folder))
        _ = try model.transcribe([Float](repeating: 0, count: CohereTranscribe.sampleRate))
        self.model = model
    }

    func unload() {
        model = nil
    }

    /// Nil when no model is loaded.
    func transcribe(_ samples: [Int16]) throws -> CohereLoopRule.Decoded? {
        try model?.transcribe(samples.map { Float($0) / 32_768 })
    }
}
