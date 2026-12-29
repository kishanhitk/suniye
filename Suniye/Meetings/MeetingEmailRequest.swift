import Foundation

/// A question that asks for the follow-up email of the meeting: "Write a
/// follow-up email.", "can you draft a quick recap email for the team?". The
/// Follow-up Email sheet answers it. An email with its own receiver, topic,
/// content, tone, length or language ("Write an email to Marcus about the
/// battery", "Draft an email that says no") is no such request. English
/// only.
enum MeetingEmailRequest {
    private static let maximumLength = 200

    /// `onlyOther`: the name of the one other person of the meeting, whom
    /// the email goes to. "Write a follow-up email to Lena" asks for the
    /// follow-up email when Lena is that person.
    static func matches(_ question: String, onlyOther: String?) -> Bool {
        let otherScript = question.unicodeScalars.contains { !$0.isASCII && CharacterSet.letters.contains($0) }
        guard question.count <= maximumLength, !otherScript else { return false }
        let names = Set(onlyOther.map { $0.lowercased().split(separator: " ").map(String.init) } ?? [])
        var words: [String] = []
        let sentences = question
            .replacing("’", with: "'")
            .replacing(/\b[fF]\/[uU]\b/, with: "follow up")
            .replacing(/\b[wW]\//, with: "with ")
            .split { ".!?:;\n".contains($0) }
        for sentence in sentences {
            for (index, token) in sentence.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'") }).enumerated() {
                let word = token.lowercased()
                // "Write Marcus a follow-up email", "to Will": a name is another receiver.
                if index > 0, token.first?.isUppercase == true, !nouns.contains(word), !names.contains(word), !["i", "i'd", "i'm", "i'll"].contains(word) {
                    return false
                }
                let isTopic = words.reversed().first { !determiners.contains($0) }.map(topicWords.contains) == true
                words += chatWords[word] ?? [token.first?.isUppercase == true || isTopic ? word : spelled(word)]
            }
        }
        guard !isStatement(Array(words.drop(while: fillerWords.contains))), !asksAQuestion(question) else { return false }
        let request = Array(words.drop { openingWords.contains($0) })
        guard !isQuestion(request), asksForEmail(request, names: names), !isAnotherEmail(request) else { return false }
        return !hasOwnContent(request, people: peopleWords.union(names)) && !hasOwnReceiver(request, names: names) && !hasOwnTopic(request)
    }

    /// "Follow-up email: when is it due?", "Write a follow-up email. What
    /// did we decide?", "The follow-up email was sent?"; but "Can you send
    /// the usual follow-up?" asks for it.
    private static func asksAQuestion(_ question: String) -> Bool {
        let parts = question.split { ".!:;\n".contains($0) }.filter { $0.contains("?") }
        return parts.contains { part in
            let words = part.lowercased().split { !($0.isLetter || $0 == "'") }.map(String.init).drop(while: fillerWords.contains)
            guard let first = words.first else { return false }
            return questionWords.contains(first) || !modals.contains(first) && !writingVerbs.contains(first) && !sendingVerbs.contains(first) && !["i", "we", "i'd"].contains(first)
        }
    }

    private static let fillerWords: Set<String> = ["hi", "hey", "hello", "ok", "okay", "so", "now", "and", "also", "please", "pls", "plz", "kindly", "just"]
    private static let modals: Set<String> = ["can", "could", "will", "would", "shall", "should", "might", "must"]

    /// "Will the team send the follow-up email?" and "I will send the
    /// follow-up email." tell or ask what someone does; "Will you write"
    /// and "I would like" ask for it.
    private static func isStatement(_ words: [String]) -> Bool {
        guard let first = words.first else { return false }
        if modals.contains(first) {
            return !words.dropFirst().prefix(1).contains(where: ["you", "u"].contains)
        }
        if ["i'll", "we'll"].contains(first) {
            return true
        }
        guard ["i", "we"].contains(first), let modal = words.dropFirst().first, modals.contains(modal) else { return false }
        return !words.dropFirst(2).prefix(1).contains(where: ["like", "love", "appreciate"].contains)
    }

    /// An email that exists: "the summary of the email", "the email we
    /// discussed".
    private static func isAnotherEmail(_ words: [String]) -> Bool {
        words.indices.contains { index in
            guard mailWords.contains(words[index]) else { return false }
            let before = words[..<index].reversed().drop { $0 != "of" && (determiners.contains($0) || kindWords.contains($0) || $0 == "up") }.first
            let after = words.dropFirst(index + 1).drop(while: ["that", "which", "we", "i", "you", "they"].contains)
            return before.map(["of", "about"].contains) == true
                || after.first.map(pastVerbs.contains) == true
        }
    }

    private static let pastVerbs: Set<String> = ["discussed", "mentioned", "talked", "got", "received", "wrote", "sent", "drafted", "saw", "read", "forwarded", "had", "agreed", "decided", "covered"]

    /// "to Marcus", "to me", "to the owners": the email goes to the
    /// attendees, or to the one other person. "to send" and "to-dos" are no
    /// receiver.
    private static func hasOwnReceiver(_ words: [String], names: Set<String>) -> Bool {
        // "Email me the summary"
        if let first = words.first, mailWords.contains(first) || sendingVerbs.contains(first), words.dropFirst().first == "me" {
            return true
        }
        return words.indices.contains { index in
            guard ["to", "cc", "bcc"].contains(words[index]),
                  let next = words.dropFirst(index + 1).first(where: { !determiners.contains($0) }) else { return false }
            let isVerb = verbs.union(writingVerbs).union(sendingVerbs).union(["dos", "doing"]).contains(next)
            return !isVerb && !attendeeWords.contains(next) && !names.contains(next)
        }
    }

    private static let attendeeWords: Set<String> = peopleWords.subtracting(["me"])
    private static let topicWords: Set<String> = ["about", "regarding", "re", "concerning", "on"]

    /// "about the deadline": the email is about one thing. "about the
    /// meeting" and "about what we decided" are the whole meeting.
    private static func hasOwnTopic(_ words: [String]) -> Bool {
        words.indices.contains { index in
            guard topicWords.contains(words[index]) else { return false }
            let phrase = words.dropFirst(index + 1).drop(while: determiners.contains).prefix { !receiverWords.union(["and", "who", "that", "which"]).contains($0) }
            guard let next = phrase.first, !["what", "how", "everything"].contains(next) else { return false }
            return !phrase.allSatisfy { meetingWords.contains($0) || partWords.contains($0) || determiners.contains($0) }
        }
    }

    /// Chat spelling: "evry1 in the mtg".
    private static let chatWords: [String: [String]] = [
        "evry1": ["everyone"], "every1": ["everyone"], "evryone": ["everyone"], "everyon": ["everyone"], "abt": ["about"], "attndees": ["attendees"],
        "attendess": ["attendees"], "fu": ["follow", "up"], "ppl": ["people"], "fyi": [], "thnx": ["thanks"], "ty": ["thanks"],
    ]

    /// A word one typing error away from a word of the rules: "evryone",
    /// "sumary", "meting". A word that the rules know stays, and so does a
    /// name ("Emil" is no "email") and a short word ("main" is no "mail").
    private static func spelled(_ word: String) -> String {
        guard word.count >= 4, !known.contains(word), !otherMeetingWords.contains(word) else { return word }
        return corrections.first { isOneEdit(word, $0) } ?? word
    }

    private static let corrections: [String] = nouns.subtracting(determiners).subtracting(peopleWords)
        .union(["attendees", "participants", "everyone", "everybody"]).filter { $0.count >= 5 }.sorted()

    /// The words of the email and its people: a typing error is corrected
    /// to one of them, and one of them with a capital letter is no name.
    private static let nouns: Set<String> = kindWords.union(partWords).union(peopleWords).union(meetingWords).union(determiners).union(allowedGerunds).union(mailWords)

    /// One letter in, out, changed, or two letters swapped.
    private static func isOneEdit(_ a: String, _ b: String) -> Bool {
        let a = Array(a), b = Array(b)
        guard abs(a.count - b.count) <= 1 else { return false }
        guard let i = zip(a, b).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset else { return true }
        if a.count == b.count {
            return a[(i + 1)...] == b[(i + 1)...]
                || i + 1 < a.count && a[i] == b[i + 1] && a[i + 1] == b[i] && a[(i + 2)...] == b[(i + 2)...]
        }
        return a.count > b.count ? a[(i + 1)...] == b[i...] : a[i...] == b[(i + 1)...]
    }

    // MARK: - An email

    private static let mailWords: Set<String> = ["email", "emails", "emial", "emal", "emaill", "mail", "mails", "mial"]
    private static let writingVerbs: Set<String> = ["write", "draft", "compose", "prepare", "create", "make", "type", "whip", "put", "do", "send", "turn", "generate", "shoot"]
    private static let kindWords: Set<String> = ["follow", "folow", "followup", "recap", "summary", "wrap", "debrief", "post", "notes", "minutes"]
    /// Mail words only after a kind word: "a follow-up note", "the recap
    /// message"; "the key message" is no email.
    private static let noteWords: Set<String> = ["note", "message", "msg"]
    private static let sendingVerbs: Set<String> = ["send", "share", "circulate", "distribute"]
    /// Verbs that ask about an email that exists: "Show me the follow-up
    /// email", "Can you get my email?".
    private static let findingVerbs: Set<String> = ["get", "give", "show", "find", "open", "read", "check", "see", "summarize", "summarise"]
    private static let startWords: Set<String> = ["thank", "e"]

    /// A mail word, "follow up" after a writing verb ("make the follow-up"),
    /// "send everyone a summary", or "summarize the meeting in an email". A
    /// request starts with a verb that makes the email, or with the email:
    /// "Marcus will send the follow-up email" and "list the emails we need
    /// to send" are other things.
    private static func asksForEmail(_ words: [String], names: Set<String>) -> Bool {
        guard let verb = words.first else { return false }
        let hasMail = words.contains(where: mailWords.contains)
            || zip(words, words.dropFirst()).contains { ["up", "followup"].contains($0) && noteWords.contains($1) }
        // "Summarize the meeting in an email", but not "Summarize the meeting email"
        if ["summarize", "summarise"].contains(verb) {
            let rest = words.dropFirst().drop(while: determiners.contains)
            guard let object = rest.first, meetingWords.contains(object) else { return false }
            let output = rest.dropFirst().drop { peopleWords.contains($0) || determiners.contains($0) || ["for", "to"].contains($0) }
            return output.first.map(["in", "as", "into", "via", "by"].contains) == true
                && output.dropFirst().first { !determiners.contains($0) }.map(mailWords.contains) == true
        }
        if findingVerbs.contains(verb) {
            return false
        }
        // "Next steps email", but not "action items from the email"
        let named = words.first { !partWords.contains($0) && !determiners.contains($0) }.map(mailWords.contains) == true
        let starts = [writingVerbs, sendingVerbs, startWords, mailWords, kindWords, determiners].contains { $0.contains(verb) }
            || partWords.contains(verb) && named
        guard starts else { return false }
        // "follow-up email owner", "the email we need to send": with no verb, only a receiver comes after the email.
        if !writingVerbs.contains(verb), !sendingVerbs.contains(verb), !(mailWords.contains(verb) && words.dropFirst().first.map { peopleWords.contains($0) || determiners.contains($0) || names.contains($0) } == true),
           let last = words.lastIndex(where: mailWords.contains), let next = words.dropFirst(last + 1).first,
           !receiverWords.contains(next), !kindWords.contains(next), !peopleWords.contains(next), !["of", "w", "please", "pls", "plz", "thx", "thanks", "asap"].contains(next) {
            return false
        }
        // "Make a note to send the follow-up email": the email is not what the request makes.
        let object = words.firstIndex { mailWords.contains($0) || kindWords.contains($0) } ?? words.count
        if zip(words[..<object], words[..<object].dropFirst()).contains(where: { $0 == "to" && (writingVerbs.contains($1) || sendingVerbs.contains($1)) }) {
            return false
        }
        if hasMail {
            return true
        }
        guard writingVerbs.contains(verb) || sendingVerbs.contains(verb) else { return false }
        // "Write the follow-up", but not "the follow-up tasks" or "a follow-up meeting"
        let ends = words.indices.compactMap { index -> Int? in
            if words[index] == "followup" { return index + 1 }
            return ["follow", "folow"].contains(words[index]) && words.dropFirst(index + 1).first == "up" ? index + 2 : nil
        }
        let followUp = ends.contains { end in
            words.dropFirst(end).first.map { !partWords.union(meetingWords).subtracting(["to", "after"]).contains($0) } ?? true
        }
        return followUp || sendingVerbs.contains(verb) && words.contains(where: kindWords.contains)
    }

    // MARK: - A question

    private static let questionWords: Set<String> = ["what", "whats", "what's", "who", "whom", "whose", "who's", "when", "where", "why", "how", "which", "did", "does", "do", "is", "are", "was", "were", "has", "have", "had", "should", "shall", "am", "isn't", "didn't", "doesn't", "wasn't"]

    /// "What should I write in the email?", "Did anyone send it?"; but "Can
    /// you write" and "Could I get" ask.
    private static func isQuestion(_ words: [String]) -> Bool {
        guard let first = words.first else { return true }
        if first == "do", let next = words.dropFirst().first, ["the", "a", "an", "my", "our", "me", "us"].contains(next) {
            return false
        }
        return questionWords.contains(first)
    }

    // MARK: - Own receiver, topic or content

    /// Words before the request: "Hi, can you please help me to".
    private static let openingWords: Set<String> = ["hi", "hey", "hello", "ok", "okay", "so", "now", "and", "also", "please", "pls", "plz", "kindly", "just", "can", "could", "would", "will", "you", "u", "i", "we", "i'd", "we'd", "want", "need", "like", "to", "help", "me", "us", "let's", "lets", "go", "ahead", "quick", "quickly", "appreciate", "it", "if"]
    /// The follow-up email is short already, as its request says.
    private static let determiners: Set<String> = ["the", "a", "an", "all", "my", "our", "your", "this", "that", "these", "those", "one", "of", "today's", "todays", "today", "yesterday", "yesterday's", "morning", "afternoon", "evening", "weekly", "daily", "monthly", "monday", "tuesday", "wednesday", "thursday", "friday", "whole", "entire", "full", "rest", "same", "usual", "normal", "standard", "proper", "short", "brief", "quick", "simple", "concise", "nice", "polite", "professional", "good"]
    private static let peopleWords: Set<String> = ["everyone", "everybody", "all", "attendees", "attendee", "attendes", "participants", "participant", "team", "group", "folks", "members", "people", "them", "they", "invitees", "others", "guys", "us", "me", "everyone's", "anyone", "whoever", "those"]
    private static let meetingWords: Set<String> = ["meeting", "meetings", "call", "session", "sync", "standup", "stand", "discussion", "chat", "conversation", "mtg", "meet", "today", "here", "joining", "attending", "coming",
        "huddle", "handover", "retro", "retrospective", "kickoff", "review", "demo", "workshop", "briefing", "catchup", "checkin", "interview", "tonight", "invite", "sprint", "planning"]
    /// What a follow-up email holds anyway.
    private static let partWords: Set<String> = ["follow", "folow", "followup", "up", "recap", "summary", "wrap", "debrief", "post", "after", "notes", "next", "steps", "action", "actions", "items", "decisions", "decision", "todos", "to", "do", "dos", "tasks", "owners", "points", "point", "key", "main", "highlights", "takeaways", "what", "who", "thanks", "thank", "you", "outcomes", "outcome", "results", "conclusions", "agreements", "minutes"]
    private static let verbs: Set<String> = ["send", "write", "draft", "share", "make", "prepare", "go", "be", "sent"]
    /// A message that the follow-up email is not, or a limit on it.
    private static let contentWords: Set<String> = [
        "say", "says", "said", "tell", "explain", "ask", "asks", "decline", "declines", "reject", "refuse", "apology", "apologize", "apologise", "sorry",
        "remind", "reminder", "chase", "nudge", "intro", "introduce", "introduction", "connect", "escalate", "escalation", "request", "reply", "respond",
        "response", "forward", "fwd", "confirm", "invite", "invitation", "complain", "complaint", "warn", "announce", "congratulate", "negotiate",
        "propose", "proposal", "pitch", "only", "nothing", "except", "excluding", "exclude", "without", "don't", "dont", "not", "no", "never", "but",
        "keep", "words", "word", "sentences", "sentence", "lines", "paragraph", "paragraphs", "bullet", "bullets", "characters", "missed", "absent",
        "outside", "external", "formal", "informal", "casual", "funny", "humorous", "firm", "stern", "angry", "harsh", "cheerful", "enthusiastic",
        "sarcastic", "apologetic", "urgent", "persuasive", "friendly", "warm", "cold", "rude", "strong", "tone", "style", "language", "translate",
        "translated", "english", "hindi", "hinglish", "spanish", "french", "german", "italian", "portuguese", "japanese", "chinese", "mandarin",
        "korean", "arabic", "russian", "dutch", "tamil", "telugu", "marathi", "bengali", "gujarati", "kannada", "urdu", "punjabi", "malayalam",
        "turkish", "polish", "swedish", "politely", "nicely", "formally", "informally", "casually", "firmly", "gently", "strongly", "warmly",
        "sternly", "harshly", "just", "wasn't", "weren't", "didn't", "isn't", "doesn't",
    ]
    private static let allowedGerunds: Set<String> = ["joining", "attending", "coming", "summarizing", "summarising", "covering", "including", "listing", "recapping", "thanking", "following", "meeting", "outlining", "highlighting", "morning", "evening", "everything", "writing", "drafting", "preparing", "making"]
    /// Every word of a request is a word that the rules know: "to Priya and
    /// Marcus" and "about next quarter" are other requests.
    private static let receiverWords: Set<String> = ["to", "for", "cc", "bcc", "with", "about", "regarding", "re", "on", "from", "into"]
    private static let linkWords: Set<String> = ["and", "or", "n", "who", "that", "which", "was", "were", "is", "are", "in", "at", "by", "as", "via", "out", "around", "w", "there", "joined", "attended", "came", "can", "agreed", "decided", "discussed", "covered", "talked", "went", "over", "reviewed", "we", "i", "it",
        "like", "always", "usually", "normally", "usual", "format", "ready", "owns", "does", "deadlines", "deadline", "due", "when", "dates",
        "thx", "cheers", "ton", "lot", "much", "so", "before", "end", "eod", "day", "together", "time", "include", "includes",
        "cover", "covers", "content", "needful", "kind", "mind", "really", "present", "attend", "owes", "comes", "goes", "happens", "person",
        "asap", "advance", "decide", "stuff", "blockers", "pending"]

    private static let known: Set<String> = mailWords.union(writingVerbs).union(kindWords).union(noteWords).union(sendingVerbs).union(findingVerbs)
        .union(questionWords).union(openingWords).union(determiners).union(peopleWords).union(meetingWords).union(partWords).union(verbs)
        .union(contentWords).union(allowedGerunds).union(receiverWords).union(linkWords).union(startWords)

    /// A word of a message, tone, limit or language, a number, or a word
    /// that the rules do not know: "email the client the recap", "about next
    /// quarter", "a budget recap email". A word of the meeting's name is no
    /// content: "the recap of today's quarterly budget review".
    private static func hasOwnContent(_ words: [String], people: Set<String>) -> Bool {
        words.indices.contains { index in
            let word = words[index]
            if contentWords.contains(word) || word.contains(where: \.isNumber) {
                return true
            }
            // "Email everyone that the meeting moved", "so everyone is ready", "in my notes"
            if ["that", "so"].contains(word), let next = words.dropFirst(index + 1).first,
               determiners.contains(next) || peopleWords.contains(next) || meetingWords.contains(next) {
                return true
            }
            if ["in", "into"].contains(word), words.dropFirst(index + 1).drop(while: determiners.contains).first == "notes" {
                return true
            }
            // "my notes", "our action items": the user's own text or tasks
            if ["my", "our"].contains(word), let next = words.dropFirst(index + 1).first, ["notes", "action", "actions", "tasks", "todos", "items", "to"].contains(next) {
                return true
            }
            // "for tomorrow's meeting", "the next call"
            if otherMeetingWords.contains(word), words.dropFirst(index + 1).prefix(3).contains(where: meetingWords.contains) {
                return true
            }
            return !known.contains(base(word)) && !people.contains(base(word)) && !namesTheMeeting(words, at: index)
        }
    }

    /// The word stands in a run of at most three words before a meeting
    /// word, after a determiner or a word that starts the meeting's name.
    private static func namesTheMeeting(_ words: [String], at index: Int) -> Bool {
        guard let head = words[index...].prefix(4).firstIndex(where: meetingWords.contains), head > index,
              words[index..<head].allSatisfy({ !known.contains(base($0)) && !otherMeetingWords.contains($0) || determiners.contains($0) || peopleWords.contains($0) || meetingWords.contains($0) }) else { return false }
        let before = words[..<index].reversed().drop { !meetingNameStarts.contains($0) && (!known.contains(base($0)) || determiners.contains($0)) }
        return before.first.map(meetingNameStarts.contains) == true
    }

    private static let meetingNameStarts: Set<String> = ["from", "of", "after", "for", "at", "in"]
    /// "for the upcoming review", "of last week's sync": another meeting.
    private static let otherMeetingWords: Set<String> = ["upcoming", "next", "last", "previous", "future", "week's", "month's", "tomorrow's", "tomorrow", "other", "both", "first", "second", "before", "earlier"]

    /// "team" of "team's".
    private static func base(_ word: String) -> String {
        word.hasSuffix("'s") ? String(word.dropLast(2)) : word
    }
}
