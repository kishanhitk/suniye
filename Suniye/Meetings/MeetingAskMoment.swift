import Foundation

/// A question about the moment at which the user asks it. A small model does
/// not know that moment: it answers "What did they just say?" with a summary
/// of the whole call, and "What did I miss?" with the tasks of the user.
enum MeetingAskMoment {
    /// "What did they just say?", "What are we talking about?"
    case now
    /// "What did I miss?", "Catch me up."
    case soFar

    /// Nil for a question about the content of the meeting. `now` needs a
    /// meeting that still records.
    init?(_ question: String, isRecording: Bool) {
        let asked = question.replacing(Self.courtesy, with: "")
        let topic = asked.replacing(Self.rightNow, with: "")
        if isRecording, Self.asksForWords(asked) || Self.asksForTopic(topic, now: topic != asked) {
            self = .now
        } else if Self.missed.contains(where: { asked.contains($0) }) {
            self = .soFar
        } else {
            return nil
        }
    }

    private static func asksForWords(_ question: String) -> Bool {
        lastWords.contains { question.contains($0) }
    }

    private static func asksForTopic(_ question: String, now: Bool) -> Bool {
        topic.contains { question.contains($0) } || now && question.contains(present)
    }

    private static let courtesy = /(?:\W+(?:again|please|pls))*\W*$/.ignoresCase()
    private static let rightNow = /(?:\W+(?:right now|now|rn|atm|at (?:the|this) moment|at this point|at present|currently|here))+$/.ignoresCase()
    /// "Which part are we at right now?", "Topic right now?"
    private static let present = /\b(?:(?:are|r) (?:we|they)|(?:we|they)['’]?re|topic|subject|discussion|conversation|convo)\b/.ignoresCase()

    private static let lastWords = [
        // Not "Just tell me the date." or "I just joined."
        /\bjust (?!joined\b|arrived\b)(?:now|said|told|gave|made|\w+ed)\b/,
        /\bdid\b.* just (?!the\b|an?\b)/,
        /\b(?:secs?|seconds?|moment) ago\b/,
        // Not "What was the last price?"
        /\blast (?:thing|bit|part|point|words?|sent[ea]nces?|lines?|comment|question|half minute|(?:few|couple(?: of)?|\d+) (?:words|sentences|lines|sec\w*))\b/,
        /\b(?:did|could)(?:n['’]?t| not) (?:catch|hear|get|follow|understand) (?:that|it|him|her|them)\b/,
        // Not "What did they say about the budget?"
        /\bwhat(?:['’]?d| did)? (?:he|she|they) sa(?:y|id)(?: right| now| rn| before| this)*$/,
        /\bwhat (?:did (?:he|she|they)|does (?:that|it|this)) mean(?: by (?:that|it|this))?$/,
        /(?:\b(?:is|are|r)|what['’]?s) (?:he|she|they) saying$/,
        /\bwhat was (?:that(?: \w+){0,2}|it|said|the question)$/,
        // Nothing but "Sorry, what?" or "Can you repeat that?"
        /^(?:\W*\b(?:sorry|huh|eh|pardon|wait|what|was|come|say|repeat|rewind|again|one more time|that|it|this|i|missed|can|could|you|u)\b)+$/
    ].map { $0.ignoresCase() }

    private static let topic = [
        // Not "What were they talking about in the first part?"
        /(?:\b(?:is|are|r|re)|what['’]?s)\b.*\b(?:talking|being talked|speaking|arguing|on) about$/,
        /(?:\b(?:is|are|r|re)|what['’]?s)\b.*\b(?:discussing|debating|explaining|describing|presenting|going over|being (?:discussed|said))$/,
        /\b(?:are|r) (?:we|they) (?:on|at)$|\bwhere (?:are|r) we$|\bmoved? (?:on )?to$/,
        /(?:\bis|what['’]?s) (?:happening|going on|this about)$/,
        /\b(?:is|current|what['’]?s) (?:the )?(?:current )?(?:topic|subject|discussion|conversation|convo)(?: about)?$/,
        /\b(?:topic|subject|agenda)\b.*\b(?:(?:are|r) (?:we|they)|(?:we|they)['’]?re|is (?:this|it))\b/,
        /\b(?:are|r) (?:we|they)\b.*\b(?:topic|subject|agenda)\b/
    ].map { $0.ignoresCase() }

    private static let missed = [
        // Not "Catch me up on the budget."
        /\b(?:catch (?:me|us) up|fill (?:me|us) in|(?:get|bring) (?:me|us) up to (?:speed|date))\b(?! (?:on|about|with)\b)/,
        /\bwhat (?:did I miss|have I missed|I missed)(?: so far)?$/
    ].map { $0.ignoresCase() }
}
