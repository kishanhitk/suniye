import ArgumentParser
import Foundation
import SuniyeControl

/// Values that people type on the command line. A wrong one is a usage error.
enum Parse {
    /// `7d`, `24h`, `30m`, a day `2026-11-20` (from its local midnight), or
    /// ISO 8601.
    static func since(_ text: String, now: Date = Date()) throws -> Date {
        if let unit = text.last, let amount = Int(text.dropLast()), amount > 0 {
            let seconds: Double? = switch unit {
            case "d": 86_400
            case "h": 3600
            case "m": 60
            default: nil
            }
            if let seconds {
                return now.addingTimeInterval(-Double(amount) * seconds)
            }
        }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        if text.count == 10, let date = day.date(from: text) {
            return Calendar.current.startOfDay(for: date)
        }
        if let date = ControlDates.date(from: text) {
            return date
        }
        throw ValidationError("--since takes 7d, 24h, 30m, a day such as 2026-11-20, or an ISO 8601 time.")
    }

    /// A time on the meeting page's clock: `4:05`, `04:05`, `1:04:05`, with
    /// an optional `.250`.
    static func clock(_ text: String, option: String) throws -> Int {
        guard let milliseconds = TranscriptClock.milliseconds(from: text) else {
            throw ValidationError("\(option) takes a time such as 12:30, 1:02:03 or 12:30.250.")
        }
        return milliseconds
    }

    /// The text of --text, --stdin or --file. Exactly one of them.
    static func text(text: String?, stdin: Bool, file: String?) throws -> String {
        let given = [text != nil, stdin, file != nil].filter { $0 }.count
        guard given == 1 else {
            throw ValidationError("Give exactly one of --text, --stdin and --file.")
        }
        if let text {
            return text
        }
        if stdin {
            return String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        }
        let url = URL(fileURLWithPath: file ?? "", relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true))
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw ControlError(.invalidValue, "Cannot read \(url.path): \(error.localizedDescription)")
        }
    }
}
