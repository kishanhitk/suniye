import Foundation

/// How much of the meeting a question is about that names no subject. A small
/// model does not know the moment at which the user asks: it answers "What did
/// they just say?" with a summary of the whole call, and "What did I miss?"
/// with the tasks of the user.
enum MeetingAskMoment: Equatable {
    /// "What did they just say?", "What are we talking about?"
    case now
    /// "What did I miss in the last 10 minutes?", "Summarize the last hour."
    case last(seconds: Int)
    /// "What did I miss?", "Catch me up."
    case soFar
    /// "Summarize this meeting.", "Key takeaways?"
    case all

    private static let maximumLength = 120

    /// Nil for a question about the content of the meeting. A pattern matches
    /// all that stands between the opening and the ending: "Who offered to
    /// catch me up?" and "Do my notes match what he just said?" need more than
    /// this moment.
    init?(_ question: String) {
        guard question.prefix(Self.maximumLength + 1).count <= Self.maximumLength else { return nil }
        func asked(_ question: String) -> String {
            question.replacing(Self.opening, with: "").replacing(Self.ending, with: "")
        }
        func matches(_ patterns: [Regex<Substring>], _ text: String) -> Bool {
            patterns.contains { text.wholeMatch(of: $0.ignoresCase()) != nil }
        }
        let span = question.firstMatch(of: Self.span)
        let rest = asked(question.replacing(Self.span, with: "")).replacing(Self.wholeMeeting, with: "").replacing(Self.ending, with: "")
        // "I was away for 10 minutes, what happened?", but not "What did we talk about for 10 minutes?"
        let namesEnd = span.map { $0.last != nil || !asked(String(question[$0.range.upperBound...])).isEmpty } ?? false
        if let span, matches(Self.missed, rest) || namesEnd && (rest.isEmpty || matches(Self.recap, rest)) {
            let seconds = Self.seconds(count: span.count, unit: span.unit)
            self = seconds < 60 ? .now : .last(seconds: seconds)
        } else if matches(Self.missed, rest), !question.contains(Self.justBefore) {
            self = .soFar
        } else if matches(Self.lastWords + Self.currentTopic, asked(question)) {
            self = .now
        } else if span == nil, matches(Self.recap, rest) {
            self = .all
        } else {
            return nil
        }
    }

    /// Of "10" and "minutes", of "a few" and "min", or of "half hour" alone.
    private static func seconds(count: Substring?, unit: Substring) -> Int {
        let words = (count ?? "").lowercased().split(separator: " ")
        let count = words.compactMap { Int($0) ?? numbers[$0] }.first ?? 1
        let unit = unit.lowercased()
        return count * (unit.hasPrefix("half") ? 1_800 : unit.hasPrefix("h") ? 3_600 : unit.hasPrefix("m") ? 60 : 1)
    }

    private static let numbers: [Substring: Int] = ["couple": 2, "two": 2, "three": 3, "four": 4, "few": 5, "five": 5, "ten": 10, "fifteen": 15, "twenty": 20, "thirty": 30]

    /// "in the last 10 minutes", and the "for 10 minutes" of "I was away for
    /// 10 minutes, what did I miss?"
    private static let span = #/
        \ ?(?: (?:\b(?:in|during|from|over|within|of|for|on|about)\ )?(?:\b(?:the|these|those)\ )?\b(?<last>last|past|previous)
          | \bfor(?:\ (?:about|around|like|maybe))? )
        \ (?:(?<count>\d{1,3}|an?|(?:a\ )?few|(?:a\ )?couple(?:\ of)?|two|three|four|five|ten|fifteen|twenty|thirty)[\ -]?)?
        (?<unit>half(?:\ an?)?\ hour|h(?:(?:ou)?rs?)?|m(?:in(?:ute)?s?)?|s(?:ec(?:ond)?s?)?)\b
        /#.ignoresCase()

    /// "of this meeting", "today" and "what we discussed" name the meeting, not
    /// a subject in it.
    private static let wholeMeeting = #/
        (?:\W+(?:
            (?:for\ )?today
            | (?:(?:of|in|from|for|during|on|at)\ )?(?:(?:the|this|that|our|today['’]?s)\ )?(?:(?:whole|entire|full)\ )?(?:meeting|call|conversation|discussion|session|recording|transcript)
            | (?:(?:of|from|on)\ )?(?:what|everything)\ (?:(?:we|they)\ (?:discussed|covered|talked\ about|went\ over)|was\ (?:discussed|covered|said)|happened)
        ))*\W*$
        /#.ignoresCase()

    /// "Sorry, can you", "I just joined," and "my wifi died", but not "On the
    /// budget," or "Was the price agreed?": the answer would leave them out.
    private static let opening = #/
        ^(?:\W*\b(?:
            (?:sorry|sry|wait|hold\ on|hey|hi|oh|ok|okay|so|and|huh|quick|please|pls|one\ more\ time)\b
            | (?:can|could|would)\ (?:you|u)\b
            | (?:tell|give|show)\ me\b
            | (?:i\ )?(?:missed|(?:did|could)n['’]?t\ (?:catch|hear|get))\ (?:that|it|him|her|them)\b(?=\W*\w)
            | (?:
                (?:i\ |i['’]?(?:m|ve|d)\ )?(?:just\ )?(?:was|wasn['’]?t|had|been|got|came|went|joined|stepped|looked|zoned|lost|dropped|left|late|back|away)
                | (?:my\ |the\ )?(?:audio|sound|wifi|internet|connection|line|headphones)
            )\b[^.,;:?!]*?(?:[.,;:!](?=\W*\w)|(?=\b(?:what|(?:catch|fill)\ (?:me|us)|(?:can|could)\ (?:you|u))\b))
        ))*\W*
        /#.ignoresCase()

    private static let ending = #/
        (?:\W+(?:
            please|pls|again|one\ more\ time|so\ far|or\ so|(?:un)?till?\ now|for\ (?:me|us)|quick|quickly|real\ quick|fast
            | now|right\ now|just\ now|rn|atm|at\ (?:the|this)\ (?:moment|point|stage)|at\ present|this\ (?:minute|second)|currently|here
            | right\ before\ th(?:is|at)|a\ (?:second|sec|moment)\ ago|a\ few\ (?:seconds|secs)\ ago
        ))*\W*$
        /#.ignoresCase()

    /// "What did I miss just now?" and "My audio cut out for a few seconds,
    /// what did I miss?" ask for the last words.
    private static let justBefore = /(?:just now|right before th(?:is|at)|ago)\W*$|\bfor (?:(?:a|one|a few|a couple of|some|\d+) )?(?:seconds?|secs?|moment)\b/.ignoresCase()

    private static let missed = [
        /what (?:did I miss|have I missed|I missed)(?: while I was (?:out|away|gone))?/,
        /what (?:happened|was said|did (?:we|they) (?:say|discuss|cover|talk about)) while I was (?:out|away|gone)/,
        /(?:catch (?:me|us) up|fill (?:me|us) in|(?:get|bring) (?:me|us) up to (?:speed|date))(?: on what I missed)?/,
        /(?:(?:a |the )?(?:quick |short )?(?:summary|recap|gist) of|summari[sz]e|recap) what I missed/
    ]

    /// "what were about" is "What were the last 10 minutes about?" without its
    /// time.
    private static let recap = [
        /(?:(?:can|could|may) I (?:get|have|see) |I (?:need|want) |(?:write|make|create|generate|provide|prepare|draft|do|get|send) (?:(?:me|us|up) )?)?(?:(?:a|an|the) )?(?:(?:quick|short|brief|concise|full|high[- ]level|general|meeting|call) )*(?:summary|recap|overview|rundown|tl;?dr|minutes|gist)/,
        /(?:summari[sz]e|recap|sum up|sum it up)(?: (?:it|this|that|everything|it all|all of (?:it|this)))?/,
        /(?:what (?:are|were) |what['’]?re )?(?:the )?(?:(?:key|main|most important|important|biggest|top) )*(?:points|takeaways|highlights|things)(?: (?:that )?(?:we|they) (?:discussed|covered|talked about|went over))?/,
        /what(?: all)?(?:(?: has|['’]s)? happened| (?:was|were) about|(?: was| has been|['’]?s been) (?:discussed|covered|talked about)| (?:did|have) (?:we|they|you|you guys) (?:discuss|cover|talk about|go over|discussed|covered|talked about|gone over|been discussing|been talking about))/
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
