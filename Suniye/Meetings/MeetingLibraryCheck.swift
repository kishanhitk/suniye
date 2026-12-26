import Foundation
import NaturalLanguage

/// Keeps the sentences of an Ask your meetings reply that a line about the
/// question supports, each with that line. The model reads single lines of
/// many meetings, so it writes more that the question is not about than a
/// model that reads one whole meeting.
struct MeetingLibraryCheck {
    /// A time of the reply cites a line at most this far from it.
    private static let nearSeconds = 60

    let lines: [MeetingAskLine]
    let terms: MeetingTerms
    /// The lines that the question is about.
    let candidates: [Int]
    /// The meeting of each number of the prompt. Each time cites a line of
    /// its own meeting only: near the time, else by the words. A time with
    /// no number, or with a number that the prompt does not have, is no
    /// time, and a sentence whose times are all no time goes.
    let meetings: [Int: UUID]

    func result(of reply: String) throws -> MeetingAnswerResult {
        let reply = try MeetingReply(reply)
        let tagger = MeetingTerms.tagger()
        return MeetingAnswerResult(reply) { _, sentence in outcome(of: sentence, tagger: tagger) }
    }

    /// "The transcript does not say who owns it."
    static func isRefusal(_ text: String) -> Bool {
        text.lowercased().contains(refusal)
    }

    /// Nil for a sentence that the answer leaves out.
    private func outcome(of sentence: MeetingReply.Sentence, tagger: NLTagger) -> MeetingAnswerResult.Outcome? {
        let wanted = MeetingTerms.terms(in: sentence.text, tagger: tagger)
        if sentence.times.isEmpty {
            guard !Self.isRefusal(sentence.text) else { return nil }
            return terms.best(for: wanted, in: candidates).map { .placedByWords(MeetingAnswer.Cite(lines[$0.index])) }
        }
        for time in sentence.times {
            guard let meeting = time.meeting.flatMap({ meetings[$0] }) else { continue }
            let own = candidates.filter { lines[$0].meetingID == meeting }
            if let line = terms.best(for: wanted, in: own.filter { abs(lines[$0].seconds - time.seconds) <= Self.nearSeconds }) {
                return .cited(MeetingAnswer.Cite(lines[line.index]), moved: lines[line.index].seconds != time.seconds)
            }
            if let line = terms.best(for: wanted, in: own) {
                return .placedByWords(MeetingAnswer.Cite(lines[line.index]))
            }
        }
        return nil
    }

    private static let refusal = /\b(?:(?:transcript|meetings?|notes|conversation|text|it|they)\s+(?:does|do|did)(?: not|n't)(?: \w+ly)? (?:say|mention|contain|include|specify|state|have|tell|answer|indicate|provide)|i (?:cannot|can't|could not|couldn't|do not|don't) (?:find|answer|tell|determine|have|see|know)|no (?:information|mention|details?)|(?:is|are|was|were)(?: not|n't)(?: \w+ly)? (?:mentioned|discussed|stated|specified|said|given))\b/
}
