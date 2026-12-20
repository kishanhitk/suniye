import Foundation

/// Finds the transcript lines that share the most words with a line of the
/// summary. It is a text match on the Mac, not the lines that the model read.
struct MeetingLineMatcher: Sendable {
    static let limit = 3

    private let segments: [MeetingSegment]
    private let terms: MeetingTerms

    init(segments: [MeetingSegment]) {
        self.segments = segments
        terms = MeetingTerms(lines: segments.map(\.text))
    }

    /// The matches of each line that has some.
    func matches(for lines: some Sequence<String>) -> [String: [MeetingSegment]] {
        let tagger = MeetingTerms.tagger()
        var found: [String: [MeetingSegment]] = [:]
        for line in lines {
            let segments = matches(for: MeetingTerms.terms(in: line, tagger: tagger))
            if !segments.isEmpty {
                found[line] = segments
            }
        }
        return found
    }

    /// The segment with the largest share of the words of `line`.
    func best(for line: String) -> MeetingSegment? {
        terms.best(for: MeetingTerms.terms(in: line, tagger: MeetingTerms.tagger()), in: segments.indices).map { segments[$0.index] }
    }

    /// Up to `limit` segments with the largest shares, in time order.
    private func matches(for wanted: Set<String>) -> [MeetingSegment] {
        let best = terms.shares(of: wanted, in: segments.indices)
            .sorted { $0.share != $1.share ? $0.share > $1.share : $0.index < $1.index }
            .prefix(Self.limit)
            .map(\.index)
        return best.sorted().map { segments[$0] }
    }
}
