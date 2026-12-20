import Foundation

/// One meeting track on disk: 16 kHz, mono, 16-bit PCM WAV. The writer
/// appends as audio arrives and writes the sizes in the header when it
/// closes; the reader and crash recovery use the file length instead.
enum MeetingAudioFormat {
    static let sampleRate = 16_000
    static let headerSize = 44
    static let bytesPerSample = 2
    /// The most samples that the 32-bit size fields of the header can count:
    /// about 37 hours.
    static let headerSamples = (Int(UInt32.max) - 36) / bytesPerSample
    /// The most samples that a recording puts in a file: a minute less than
    /// `headerSamples`, so the live check stops the recording before the
    /// file is full.
    static let maximumSamples = headerSamples - 60 * sampleRate

    /// Whole samples after the header of a file `fileLength` bytes long.
    static func sampleCount(fileLength: Int) -> Int {
        max(0, fileLength - headerSize) / bytesPerSample
    }

    /// RMS below this (about -60 dBFS) is silence.
    static let silenceLevel: Float = 0.001
    /// 100 ms.
    static let soundWindowSamples = sampleRate / 10

    static func rms<Samples: Collection>(_ samples: Samples) -> Float where Samples.Element == Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for sample in samples {
            sum += sample * sample
        }
        return (sum / Float(samples.count)).squareRoot()
    }

    /// The 16-bit value that the file holds for `sample`; values outside
    /// -1...1 are clipped.
    static func pcm(_ sample: Float) -> Int16 {
        Int16(min(1, max(-1, sample)) * Float(Int16.max))
    }

    static func float(_ value: Int16) -> Float {
        Float(value) / Float(Int16.max)
    }

    /// `samples` as a read of the file gives them back.
    static func stored(_ samples: [Float]) -> [Float] {
        samples.map { float(pcm($0)) }
    }

    /// True when a 100 ms window of `samples` reaches `silenceLevel`.
    static func hasSound(_ samples: ArraySlice<Float>) -> Bool {
        stride(from: samples.startIndex, to: samples.endIndex, by: soundWindowSamples).contains { start in
            rms(samples[start ..< min(start + soundWindowSamples, samples.endIndex)]) >= silenceLevel
        }
    }
}

enum MeetingAudioFileError: LocalizedError, Equatable {
    case notAWaveFile(String)
    case full

    var errorDescription: String? {
        switch self {
        case let .notAWaveFile(name):
            return "\(name) is not a meeting audio file."
        case .full:
            return "The meeting audio file is full."
        }
    }
}

final class MeetingAudioFileWriter {
    /// True for a write that failed because the volume is full.
    static func isOutOfSpace(_ error: Error) -> Bool {
        let error = error as NSError
        switch (error.domain, error.code) {
        case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError), (NSPOSIXErrorDomain, Int(ENOSPC)):
            return true
        default:
            return (error.userInfo[NSUnderlyingErrorKey] as? Error).map(isOutOfSpace) ?? false
        }
    }

    private let handle: FileHandle
    private var samplesWritten = 0

    init(url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: Self.header(dataBytes: 0))
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    /// Writes after the samples that the file at `url` holds.
    init(appendingTo url: URL) throws {
        handle = try FileHandle(forWritingTo: url)
        let length = Int(try handle.seekToEnd())
        guard length >= MeetingAudioFormat.headerSize else {
            throw MeetingAudioFileError.notAWaveFile(url.lastPathComponent)
        }
        samplesWritten = MeetingAudioFormat.sampleCount(fileLength: length)
        // A torn last sample goes, so the new samples stay aligned.
        try handle.truncate(atOffset: UInt64(MeetingAudioFormat.headerSize + samplesWritten * MeetingAudioFormat.bytesPerSample))
    }

    deinit {
        try? handle.close()
    }

    /// `samples` are 16 kHz floats. A write past
    /// `MeetingAudioFormat.headerSamples` throws `full` and writes nothing.
    func append(_ samples: [Float]) throws {
        guard !samples.isEmpty else { return }
        guard samplesWritten + samples.count <= MeetingAudioFormat.headerSamples else { throw MeetingAudioFileError.full }
        var data = Data(count: samples.count * MeetingAudioFormat.bytesPerSample)
        data.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: Int16.self)
            for (index, sample) in samples.enumerated() {
                out[index] = MeetingAudioFormat.pcm(sample).littleEndian
            }
        }
        try handle.write(contentsOf: data)
        samplesWritten += samples.count
    }

    func close() throws {
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Self.header(dataBytes: samplesWritten * MeetingAudioFormat.bytesPerSample))
        try handle.synchronize()
        try handle.close()
    }

    static func header(dataBytes: Int) -> Data {
        var data = Data()
        func append(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func append(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + dataBytes))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(MeetingAudioFormat.sampleRate))
        append(UInt32(MeetingAudioFormat.sampleRate * MeetingAudioFormat.bytesPerSample))
        append(UInt16(MeetingAudioFormat.bytesPerSample))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(dataBytes))
        return data
    }

    /// Cuts the file after `count` samples; a shorter file stays as it is.
    static func truncate(at url: URL, toSamples count: Int) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let length = Int(try handle.seekToEnd())
        let kept = MeetingAudioFormat.headerSize + count * MeetingAudioFormat.bytesPerSample
        guard length > kept else { return }
        try handle.truncate(atOffset: UInt64(kept))
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: header(dataBytes: count * MeetingAudioFormat.bytesPerSample))
    }

    /// Adds silence until the file holds `count` samples; a longer file stays
    /// as it is.
    static func extend(at url: URL, toSamples count: Int) throws {
        let writer = try MeetingAudioFileWriter(appendingTo: url)
        let block = MeetingAudioFormat.sampleRate
        while writer.samplesWritten < count {
            try writer.append([Float](repeating: 0, count: min(block, count - writer.samplesWritten)))
        }
        try writer.close()
    }

    /// Rewrites the size fields from the real file length. Run on a file that
    /// a crash left behind before it is read.
    static func repairHeader(at url: URL) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let length = Int(try handle.seekToEnd())
        guard length >= MeetingAudioFormat.headerSize else {
            throw MeetingAudioFileError.notAWaveFile(url.lastPathComponent)
        }
        let dataBytes = MeetingAudioFormat.sampleCount(fileLength: length) * MeetingAudioFormat.bytesPerSample
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: header(dataBytes: dataBytes))
    }
}

enum MeetingAudioFileReader {
    /// `range` counts samples. A range past the end is cut to the file.
    static func samples(at url: URL, range: Range<Int>? = nil) throws -> [Float] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: MeetingAudioFormat.headerSize) ?? Data()
        guard header.count == MeetingAudioFormat.headerSize, header.prefix(4) == Data("RIFF".utf8) else {
            throw MeetingAudioFileError.notAWaveFile(url.lastPathComponent)
        }
        let fileLength = Int(try handle.seekToEnd())
        let totalSamples = MeetingAudioFormat.sampleCount(fileLength: fileLength)
        let wanted = range ?? 0 ..< totalSamples
        let lower = min(max(0, wanted.lowerBound), totalSamples)
        let upper = min(max(lower, wanted.upperBound), totalSamples)
        guard upper > lower else { return [] }
        try handle.seek(toOffset: UInt64(MeetingAudioFormat.headerSize + lower * MeetingAudioFormat.bytesPerSample))
        let data = try handle.read(upToCount: (upper - lower) * MeetingAudioFormat.bytesPerSample) ?? Data()
        return data.withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { MeetingAudioFormat.float(Int16(littleEndian: $0)) }
        }
    }

    static func sampleCount(at url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        return MeetingAudioFormat.sampleCount(fileLength: size)
    }
}
