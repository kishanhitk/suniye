import AVFAudio
import os

/// The microphone in the app: mono 16-bit samples at the rate of the input, in order. The audio
/// session calls block, so they run on this actor and not on the main actor.
actor AppMicrophone {
    struct Piece: Sendable {
        let samples: Data
        /// Root mean square of the piece, 0 to 1.
        let rms: Float
    }

    enum Failure: Error {
        /// The audio session gave no input format: no microphone, or another app holds it.
        case noInput
    }

    enum Event: Sendable {
        case piece(Piece)
        /// Another app took the audio session, or the input changed, and the microphone stopped.
        case interrupted
    }

    /// One run of the microphone, from `start()` to `stop(_:)`.
    struct Recording: Sendable {
        let events: AsyncStream<Event>
        let sampleRate: Double
        fileprivate let id: Int
    }

    private nonisolated static let log = Logger(subsystem: "dev.suniye.ios", category: "microphone")
    private let engine = AVAudioEngine()
    private var current: (id: Int, continuation: AsyncStream<Event>.Continuation)?
    private var lastID = 0
    private var observers: [any NSObjectProtocol] = []

    /// Starts the audio session and the input. A recording that still runs ends first.
    func start() throws -> Recording {
        endCurrent()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
        try session.setActive(true)
        do {
            return try startInput(session)
        } catch {
            deactivate(session)
            throw error
        }
    }

    /// Ends the recording and its stream. A stop that comes after a newer start does nothing.
    func stop(_ recording: Recording) {
        guard current?.id == recording.id else { return }
        endCurrent()
    }

    private func endCurrent() {
        guard let current else { return }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        current.continuation.finish()
        self.current = nil
        deactivate(AVAudioSession.sharedInstance())
    }

    private func startInput(_ session: AVAudioSession) throws -> Recording {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw Failure.noInput
        }
        let (events, continuation) = AsyncStream.makeStream(of: Event.self)
        input.installTap(onBus: 0, bufferSize: 4096, format: format, block: Self.tap(continuation))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            continuation.finish()
            throw error
        }
        lastID += 1
        current = (lastID, continuation)
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [continuation] note in
                guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: raw) == .began
                else { return }
                continuation.yield(.interrupted)
            },
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [continuation] _ in
                continuation.yield(.interrupted)
            },
        ]
        return Recording(events: events, sampleRate: format.sampleRate, id: lastID)
    }

    private func deactivate(_ session: AVAudioSession) {
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            Self.log.error("The audio session did not stop: \(error, privacy: .public)")
        }
    }

    /// Runs on the audio thread: the first channel as 16-bit samples.
    private nonisolated static func tap(_ continuation: AsyncStream<Event>.Continuation) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let channel = buffer.floatChannelData?[0] else { return }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return }
            var samples = Data(count: count * MemoryLayout<Int16>.size)
            var squares: Float = 0
            samples.withUnsafeMutableBytes { bytes in
                let out = bytes.bindMemory(to: Int16.self)
                for index in 0 ..< count {
                    let value = min(max(channel[index], -1), 1)
                    squares += value * value
                    out[index] = Int16((value * 32_767).rounded())
                }
            }
            continuation.yield(.piece(Piece(samples: samples, rms: (squares / Float(count)).squareRoot())))
        }
    }
}
