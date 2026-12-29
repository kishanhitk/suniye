import Foundation

/// Holds the model on its own serial queue, so that a load of minutes or a decode of seconds
/// never holds a thread of the shared pool.
actor NanoWorker {
    private let queue = DispatchSerialQueue(label: "dev.suniye.ios.nano")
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
