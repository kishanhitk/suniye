import Foundation

// The parts of the app that the files of the two tracks name.

final class AppLogger {
    enum Level: String { case debug, info, warning, error }
    static let shared = AppLogger()
    func log(_ level: Level, _ message: String) { print("  [app log] \(level.rawValue): \(message)") }
}

enum MeetingAudioFormat { static let sampleRate = 16_000 }
