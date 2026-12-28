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

    /// The segments with the largest shares of the words of the question
    /// `line`, in time order: up to `limit`, and each one that ties with the
    /// largest share.
    func matches(forQuestion line: String) -> [MeetingSegment] {
        let shares = ranked(MeetingTerms.terms(in: line, tagger: MeetingTerms.tagger(), keepsAuxiliaries: false))
        guard let top = shares.first?.share else { return [] }
        let best = shares.prefix(Self.limit).map(\.index) + shares.dropFirst(Self.limit).prefix { $0.share == top }.map(\.index)
        return best.sorted().map { segments[$0] }
    }

    /// Up to `limit` segments with the largest shares, in time order.
    private func matches(for wanted: Set<String>) -> [MeetingSegment] {
        ranked(wanted).prefix(Self.limit).map(\.index).sorted().map { segments[$0] }
    }

    private func ranked(_ wanted: Set<String>) -> [(index: Int, share: Double)] {
        terms.shares(of: wanted, in: segments.indices)
            .sorted { $0.share != $1.share ? $0.share > $1.share : $0.index < $1.index }
    }
}
