import Foundation

extension String {
    /// Word count that also works for scripts written without spaces. A whitespace split counts a
    /// whole Japanese or Chinese sentence as one word, and Suniye ships multilingual recognizers.
    /// `.byWords` segments by the locale's rules and is faster than splitting.
    nonisolated var dictationWordCount: Int {
        var count = 0
        enumerateSubstrings(in: startIndex..., options: [.byWords, .localized]) { _, _, _, _ in
            count += 1
        }
        return count
    }
}
