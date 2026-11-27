import Foundation

/// Times on the clock of the meeting page: from the meeting start, paused time
/// included.
public enum TranscriptClock {
    /// `"04:05"`, `"1:04:05"`, `"4:05"` or `"04:05.250"` as milliseconds.
    public static func milliseconds(from text: String) -> Int? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        var fraction = 0
        if parts.count == 2 {
            let digits = parts[1]
            guard (1...3).contains(digits.count), digits.allSatisfy(\.isASCII), let value = Int(digits) else { return nil }
            fraction = value * [100, 10, 1][digits.count - 1]
        }
        let fields = parts[0].split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(fields.count), fields.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) }) else {
            return nil
        }
        let numbers = fields.compactMap { Int($0) }
        guard numbers.count == fields.count else { return nil }
        let seconds = numbers[numbers.count - 1]
        let minutes = numbers[numbers.count - 2]
        guard (0..<60).contains(seconds), minutes >= 0 else { return nil }
        if numbers.count == 3 {
            guard numbers[0] >= 0, minutes < 60 else { return nil }
        }
        let hours = numbers.count == 3 ? numbers[0] : 0
        return ((hours * 60 + minutes) * 60 + seconds) * 1000 + fraction
    }
}
