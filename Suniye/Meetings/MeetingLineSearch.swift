import Foundation

/// Finds the parts of a transcript that a question is about, with no
/// embeddings: windows of `windowLines` lines, `windowStep` apart, score the
/// weight of the wanted terms that they hold.
enum MeetingLineSearch {
    static let windowLines = 6
    static let windowStep = 3
    /// A term of the search words weighs this share of a term of the
    /// question.
    static let searchWordWeight = 0.5
    /// A window that scores less than this share of the best one is left out.
    static let cutoff = 0.5

    struct Window: Equatable {
        let lines: Range<Int>
        let score: Double
    }

    /// The weight of each wanted term that `terms` holds and that tells one
    /// line from another: 1 for a term of the question, `searchWordWeight`
    /// for a term of the search words only.
    static func wanted(question: Set<String>, searchWords: Set<String>, in terms: MeetingTerms) -> [String: Double] {
        var wanted: [String: Double] = [:]
        for term in searchWords {
            wanted[term] = searchWordWeight
        }
        for term in question {
            wanted[term] = 1
        }
        return wanted.filter { term, _ in terms.count(of: term) > 0 && terms.isTelling(term) }
    }

    /// The windows that score at least `cutoff` of the best one, best first;
    /// the earlier window first on a tie.
    static func windows(for wanted: [String: Double], in terms: MeetingTerms) -> [Window] {
        var windows: [Window] = []
        var start = 0
        while start < terms.lines.count {
            let lines = start ..< min(terms.lines.count, start + windowLines)
            let held = lines.reduce(into: Set<String>()) { $0.formUnion(terms.lines[$1]) }
            let score = score(of: wanted, held: held, in: terms)
            if score > 0 {
                windows.append(Window(lines: lines, score: score))
            }
            start += windowStep
        }
        let best = windows.map(\.score).max() ?? 0
        return windows
            .filter { $0.score >= cutoff * best }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.lines.lowerBound < $1.lines.lowerBound }
    }

    /// The windows, best first, whose new lines fit `room`; a window that
    /// does not fit is skipped and a later, smaller one can still fit.
    static func fit(_ windows: [Window], room: Int, cost: (Int) -> Int) -> [Window] {
        var kept: [Window] = []
        var lines = Set<Int>()
        var used = 0
        for window in windows {
            let added = window.lines.filter { !lines.contains($0) }
            let size = added.reduce(0) { $0 + cost($1) }
            guard used + size <= room else { continue }
            kept.append(window)
            lines.formUnion(added)
            used += size
        }
        return kept
    }

    /// The lines of `windows`, in time order.
    static func lines(of windows: [Window]) -> [Int] {
        windows.reduce(into: Set<Int>()) { $0.formUnion($1.lines) }.sorted()
    }

    private static func score(of wanted: [String: Double], held: Set<String>, in terms: MeetingTerms) -> Double {
        wanted.reduce(0) { sum, item in
            held.contains(item.key) ? sum + item.value * terms.weight(item.key) : sum
        }
    }
}
