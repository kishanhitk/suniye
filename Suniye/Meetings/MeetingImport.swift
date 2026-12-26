import AVFoundation

/// An audio or transcript file that becomes a meeting, from Import… until
/// its meeting joins the list.
struct MeetingImport: Identifiable, Equatable {
    enum Step: Equatable {
        case preparing
        /// Behind the transcript of another meeting.
        case waiting
        /// Nil until the transcript reports its first step.
        case transcribing(MeetingTranscriptProgress?)
    }

    /// The ID of the meeting it becomes.
    let id: UUID
    let fileName: String
    var step: Step

    /// The file's creation date, else its modification date.
    static func startDate(of url: URL) -> Date? {
        let dates = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return dates?.creationDate ?? dates?.contentModificationDate
    }
}

enum MeetingImportError: LocalizedError, Equatable {
    case unreadable
    case noAudio
    case tooLong
    case notEnoughSpace
    case noTranscript

    var errorDescription: String? {
        switch self {
        case .unreadable:
            "Suniye can’t read audio from this file."
        case .noAudio:
            "The file has no audio."
        case .tooLong:
            "The file is longer than 4 hours."
        case .notEnoughSpace:
            "Your Mac doesn’t have enough free space."
        case .noTranscript:
            "Suniye couldn’t find a transcript with times in this file."
        }
    }
}

/// Reads an audio file into the one 16 kHz mono track of a meeting.
enum MeetingAudioImport {
    struct Source: Sendable {
        let url: URL
        /// The file name without its extension.
        let title: String
        /// The file's creation date, else its modification date.
        let startedAt: Date?
    }

    private static let blockFrames: AVAudioFrameCount = 65_536

    /// Refuses a file that cannot become a meeting, before anything is
    /// written: one it cannot read, with no frames, longer than `limit`, or
    /// with less free space than twice its converted track.
    @concurrent static func check(_ url: URL, limit: TimeInterval, freeBytes: Int64?) async throws -> Source {
        let file = try open(url)
        let seconds = Double(file.length) / file.processingFormat.sampleRate
        guard seconds <= limit else { throw MeetingImportError.tooLong }
        if let freeBytes, freeBytes < 2 * trackBytes(seconds: seconds) {
            throw MeetingImportError.notEnoughSpace
        }
        return Source(
            url: url,
            title: url.deletingPathExtension().lastPathComponent,
            startedAt: MeetingImport.startDate(of: url)
        )
    }

    /// Writes the file to `destination` as one track, with all channels
    /// mixed, and returns its length in seconds. A cancel of the task stops
    /// it with `CancellationError`.
    @concurrent static func convert(_ source: Source, limit: TimeInterval, to destination: URL) async throws -> TimeInterval {
        do {
            return try write(source, limit: limit, to: destination)
        } catch where MeetingAudioFileWriter.isOutOfSpace(error) {
            throw MeetingImportError.notEnoughSpace
        }
    }

    private static func write(_ source: Source, limit: TimeInterval, to destination: URL) throws -> TimeInterval {
        let file = try open(source.url)
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        let resampler = try MeetingResampler(inputSampleRate: Int(format.sampleRate))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockFrames) else {
            throw MeetingImportError.unreadable
        }
        let writer = try MeetingAudioFileWriter(url: destination)
        let maximumSamples = Int(limit * Double(MeetingAudioFormat.sampleRate))
        var mono = [Float](repeating: 0, count: Int(blockFrames))
        var samples = 0
        func append(_ block: [Float]) throws {
            samples += block.count
            guard samples <= maximumSamples else { throw MeetingImportError.tooLong }
            try writer.append(block)
        }
        while file.framePosition < file.length {
            try Task.checkCancellation()
            do {
                try file.read(into: buffer, frameCount: blockFrames)
            } catch {
                AppLogger.shared.log(.error, "meeting import read failed at frame \(file.framePosition) of \(file.length) error=\(error.localizedDescription)")
                throw MeetingImportError.unreadable
            }
            let frames = Int(buffer.frameLength)
            // A compressed file can state a few frames more than it decodes;
            // a decoder that stops earlier would make a shorter meeting.
            if frames == 0, file.length - file.framePosition <= Int64(format.sampleRate) { break }
            guard frames > 0, let channelData = buffer.floatChannelData else { throw MeetingImportError.unreadable }
            for frame in 0 ..< frames {
                var sum: Float = 0
                for channel in 0 ..< channels {
                    sum += channelData[channel][frame]
                }
                mono[frame] = sum / Float(channels)
            }
            try append(mono.withUnsafeBufferPointer { try resampler.process(UnsafeBufferPointer(rebasing: $0[0 ..< frames])) })
        }
        try append(resampler.flush())
        try writer.close()
        guard samples > 0 else { throw MeetingImportError.unreadable }
        return Double(samples) / Double(MeetingAudioFormat.sampleRate)
    }

    /// The meetings of imports that a quit stopped.
    @concurrent static func deleteStaging(at folder: URL) async throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    private static func open(_ url: URL) throws -> AVAudioFile {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch {
            throw MeetingImportError.unreadable
        }
        let format = file.processingFormat
        guard format.channelCount > 0, format.sampleRate >= 8_000 else { throw MeetingImportError.unreadable }
        guard file.length > 0 else { throw MeetingImportError.noAudio }
        return file
    }

    private static func trackBytes(seconds: TimeInterval) -> Int64 {
        let samples = Int64((seconds * Double(MeetingAudioFormat.sampleRate)).rounded(.up))
        return Int64(MeetingAudioFormat.headerSize) + Int64(MeetingAudioFormat.bytesPerSample) * samples
    }
}
