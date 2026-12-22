import Foundation

// The parts of the app that SystemAudioTap.swift, MeetingResampler.swift and AudioRingDrain.swift name.

final class AppLogger {
    enum Level: String { case debug, info, warning, error }
    static let shared = AppLogger()
    func log(_ level: Level, _ message: String) { print("  [app log] \(level.rawValue): \(message)") }
}

enum AudioCaptureServiceError: Error { case ringBufferUnavailable }

enum MeetingAudioFormat { static let sampleRate = 16_000 }

enum MeetingAudioSourceEvent: Equatable, Sendable {
    case inputChanged(deviceName: String)
    case failed(String)
}

protocol MeetingAudioSource: AnyObject {
    var onSamples: (([Float]) -> Void)? { get set }
    var onEvent: ((MeetingAudioSourceEvent) -> Void)? { get set }
    func start() throws
    func stop()
}
