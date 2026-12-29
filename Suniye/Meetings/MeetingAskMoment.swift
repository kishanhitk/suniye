import Foundation

/// A question about the moment at which the user asks it. A small model does
/// not know that moment: it answers "What did they just say?" with a summary
/// of the whole call, and "What did I miss?" with the tasks of the user.
enum MeetingAskMoment {
    /// "What did they just say?", "What are we talking about?"
    case now
    /// "What did I miss?", "Catch me up."
    case soFar

    private static let maximumLength = 120

    /// Nil for a question about the content of the meeting. A pattern matches
    /// all that stands between the opening and the ending: "Who offered to
    /// catch me up?" and "Do my notes match what he just said?" need more than
    /// this moment.
    init?(_ question: String) {
        guard question.prefix(Self.maximumLength + 1).count <= Self.maximumLength else { return nil }
        let asked = question.replacing(Self.opening, with: "").replacing(Self.ending, with: "")
        func matches(_ patterns: [Regex<Substring>]) -> Bool {
            patterns.contains { asked.wholeMatch(of: $0.ignoresCase()) != nil }
        }
        if matches(Self.missed), !question.contains(Self.justBefore) {
            self = .soFar
        } else if matches(Self.lastWords) || matches(Self.currentTopic) {
            self = .now
        } else {
            return nil
        }
    }

    /// "Sorry, can you", "I just joined," and "my wifi died", but not "On the
    /// budget," or "Was the price agreed?": the answer would leave them out.
    private static let opening = #/
        ^(?:\W*\b(?:
            (?:sorry|sry|wait|hold\ on|hey|hi|oh|ok|okay|so|and|huh|quick|please|pls|one\ more\ time)\b
            | (?:can|could|would)\ (?:you|u)\b
            | (?:tell|give|show)\ me\b
            | (?:i\ )?(?:missed|(?:did|could)n['’]?t\ (?:catch|hear|get))\ (?:that|it|him|her|them)\b(?=\W*\w)
            | (?:
                (?:i\ |i['’]?(?:m|ve|d)\ )?(?:just\ )?(?:was|wasn['’]?t|had|been|got|came|went|joined|stepped|looked|zoned|left|late|back|away)
                | (?:my\ |the\ )?(?:audio|sound|wifi|internet|connection|line|headphones)
            )\b[^.,;:?!]*?(?:[.,;:!](?=\W*\w)|(?=\b(?:what|(?:catch|fill)\ (?:me|us)|(?:can|could)\ (?:you|u))\b))
        ))*\W*
        /#.ignoresCase()

    private static let ending = #/
        (?:\W+(?:
            please|pls|again|one\ more\ time|so\ far|quick|quickly|real\ quick|fast
            | now|right\ now|just\ now|rn|atm|at\ (?:the|this)\ (?:moment|point|stage)|at\ present|this\ (?:minute|second)|currently|here
            | right\ before\ th(?:is|at)|a\ (?:second|sec|moment)\ ago|a\ few\ (?:seconds|secs)\ ago
        ))*\W*$
        /#.ignoresCase()

    /// "What did I miss just now?" and "My audio cut out for a few seconds,
    /// what did I miss?" ask for the last words.
    private static let justBefore = /(?:just now|right before th(?:is|at)|ago)\W*$|\bfor (?:(?:a|one|a few|a couple of|some|\d+) )?(?:seconds?|secs?|moment)\b/.ignoresCase()

    private static let missed = [
        /what (?:did I miss|have I missed|I missed)(?: while I was (?:out|away|gone))?/,
        /(?:catch (?:me|us) up|fill (?:me|us) in|(?:get|bring) (?:me|us) up to (?:speed|date))/,
        /(?:(?:a |the )?(?:quick |short )?(?:summary|recap|gist) of|summari[sz]e|recap) what I missed/
    ]

    private static let lastWords = [
        /come|say|repeat|what|(?:repeat|say|explain|recap) (?:that|it|this|what (?:he|she|they|was)(?: just)? (?:said|mentioned))/,
        /(?:i )?(?:missed|lost|(?:did|could)(?:n['’]?t| not) (?:catch|hear|get|follow|understand)) (?:that|it|him|her|them|what (?:he|she|they|was)(?: just)? (?:said|mentioned))/,
        /what(?: exactly)?(?:['’]?d| did) (?:he|she|they|you|you guys|someone|(?:that|the) (?:guy|person|speaker))(?: just)? (?:say|ask|ask me|tell me|mean|mean by that)/,
        /what (?:does (?:that|it|this) mean|(?:he|she|they)(?: just)? (?:said|mentioned)|(?:did I|have I|I)(?: just)? miss(?:ed)?)/,
        /what was (?:it|the question|(?:just )?said|that(?: (?:about|word|name|number|thing))?)/,
        /(?:what|which)(?:(?: was|['’]?s| is) (?:the|that))? (?:word|name|number|price|date|question|phrase|term)(?: did)? (?:he|she|they) just (?:say|said|mention|mentioned|use|used|give|gave|ask|asked)/,
        /(?:(?:what (?:was|were|happened in|was said in)|repeat|explain|recap|(?:i )?(?:missed|lost|(?:did|could)(?:n['’]?t| not) (?:catch|hear|get|follow|understand))) )?(?:the |that )?last (?:thing|bit|part|point|sentence|question|comment|words?|(?:half )?minute|(?:few|couple of|\d+) (?:words|sentences|lines|seconds|secs?))(?: (?:that was )?(?:(?:he|she|they) )?(?:just )?(?:said|asked|made|mentioned))?/
    ]

    private static let currentTopic = [
        /what(?:['’]?s| is| are|['’]?re| r)? (?:we|they|he|she|you guys|people|everyone|the (?:team|group|people))(?: are|['’]?re| is)?(?: currently| now)? (?:(?:talking|speaking|arguing|on) about|discussing|saying|debating|explaining|describing|presenting|going over|covering|looking at|on|at)/,
        /what(?:['’]?s| is)(?: currently)? (?:being (?:discussed|talked about|said)|happening|going on|under discussion|(?:this|that)(?: (?:part|bit|section|discussion|conversation))? about)(?: (?:in|on) (?:the|this) (?:call|meeting))?/,
        /(?:what(?:['’]?s| is) )?(?:the )?(?:current )?(?:topic|subject|discussion|conversation|convo)(?: about)?/,
        /(?:what|which) (?:topic|subject|part|point|item|agenda item|section|slide|question|problem|issue) (?:is (?:this|it)|(?:are|r|is) (?:we|they|he|she)(?: (?:on|at|in|discussing|covering|answering|looking at|working (?:on|through)|talking about))?)/,
        /where(?: (?:are|r) we(?: (?:in|on) the agenda)?|(?:['’]?s| is) the (?:conversation|discussion)(?: at)?)/,
        /what (?:did|have) (?:we|they) moved? on to/
    ]
}
