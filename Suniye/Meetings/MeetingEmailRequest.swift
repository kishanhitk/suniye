import Foundation

/// A question that asks for the follow-up email of the meeting: "Write a
/// follow-up email.", "can you draft a recap email for the team?". The
/// Follow-up Email sheet answers it. An email with its own receiver, topic,
/// content, tone, length or language ("Write an email to Marcus about the
/// battery", "Draft an email that says no") is no such request. English
/// only; a word that the rules do not know does not stop a request.
enum MeetingEmailRequest {
    private static let maximumLength = 200

    /// `onlyOther`: the first name of the one other person of the meeting,
    /// whom the email goes to. "Write a follow-up email to Lena" asks for
    /// the follow-up email when Lena is that person.
    static func matches(_ question: String, onlyOther: String?) -> Bool {
        let otherScript = question.unicodeScalars.contains { !$0.isASCII && CharacterSet.letters.contains($0) }
        guard question.count <= maximumLength, !otherScript else { return false }
        let words = question.lowercased()
            .replacing("’", with: "'")
            .replacing(/\bf\/u\b/, with: "follow up")
            .replacing(/\bw\//, with: "with ")
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }
            .flatMap { chatWords[String($0)] ?? [String($0)] }
            .map(spelled)
        let request = Array(words.drop { openingWords.contains($0) })
        guard !isQuestion(request), asksForEmail(request) else { return false }
        var people = peopleWords
        if let onlyOther {
            people.insert(onlyOther.lowercased())
        }
        return !hasOwnContent(request, people: people)
    }

    /// Chat spelling: "evry1 in the mtg".
    private static let chatWords: [String: [String]] = [
        "evry1": ["everyone"], "every1": ["everyone"], "evryone": ["everyone"], "everyon": ["everyone"], "abt": ["about"], "attndees": ["attendees"],
        "attendess": ["attendees"], "fu": ["follow", "up"], "fyi": [], "thnx": ["thanks"], "ty": ["thanks"],
    ]

    /// A word one typing error away from a word of the rules: "evryone",
    /// "sumary", "meting". Short words stay: "main" is no "mail".
    private static func spelled(_ word: String) -> String {
        guard word.count >= 4, !vocabulary.contains(word) else { return word }
        return vocabulary.first { $0.count >= 5 && isOneEdit(word, $0) } ?? word
    }

    private static let vocabulary: [String] = Array(
        mailWords.union(kindWords).union(peopleWords).union(meetingWords).union(partWords).union(determiners).union(writingVerbs).union(allowedGerunds)
    ).sorted()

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
    /// Verbs that ask for an email that exists: "Give me the email", "Can
    /// you get my email?".
    private static let findingVerbs: Set<String> = ["get", "give", "show", "find", "open", "read", "check", "see"]
    private static let startWords: Set<String> = ["summarize", "summarise", "thank", "e"]

    /// A mail word, "follow up" after a writing verb ("make the follow-up"),
    /// or "send everyone a summary". A request starts with a verb that
    /// makes the email, or with the email: "Marcus will send the follow-up
    /// email" and "list the emails we need to send" are other things.
    private static func asksForEmail(_ words: [String]) -> Bool {
        guard let verb = words.first else { return false }
        // "Next steps email", but not "action items from the email"
        let named = words.first { !partWords.contains($0) && !determiners.contains($0) }.map(mailWords.contains) == true
        let starts = [writingVerbs, sendingVerbs, findingVerbs, startWords, mailWords, kindWords, determiners].contains { $0.contains(verb) }
            || partWords.contains(verb) && named
        guard starts else { return false }
        let hasKind = words.contains(where: kindWords.contains)
        if findingVerbs.contains(verb) {
            return hasKind && words.contains(where: mailWords.contains)
        }
        let note = zip(words, words.dropFirst()).contains { (kindWords.contains($0) || $0 == "up") && noteWords.contains($1) }
        if words.contains(where: mailWords.contains) || note {
            return true
        }
        guard writingVerbs.contains(verb) || sendingVerbs.contains(verb) else { return false }
        let followUp = words.contains("followup") || zip(words, words.dropFirst()).contains { ["follow", "folow"].contains($0) && $1 == "up" }
        return followUp || sendingVerbs.contains(verb) && hasKind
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
    private static let determiners: Set<String> = ["the", "a", "an", "all", "my", "our", "your", "this", "that", "these", "those", "one", "of", "today's", "todays", "today", "yesterday", "yesterday's", "this", "morning", "afternoon", "evening", "weekly", "daily", "monthly", "monday", "tuesday", "wednesday", "thursday", "friday", "whole", "entire", "full", "rest", "same", "usual", "normal", "standard", "proper", "short", "brief", "quick", "simple", "concise", "nice", "polite", "professional", "good"]
    private static let peopleWords: Set<String> = ["everyone", "everybody", "all", "attendees", "attendee", "attendes", "participants", "participant", "team", "group", "folks", "members", "people", "them", "they", "invitees", "others", "guys", "us", "me", "everyone's", "anyone", "whoever", "those"]
    private static let meetingWords: Set<String> = ["meeting", "meetings", "call", "session", "sync", "standup", "stand", "discussion", "chat", "conversation", "mtg", "meet", "today", "here", "joining", "attending", "coming", "time"]
    /// What a follow-up email holds anyway.
    private static let partWords: Set<String> = ["follow", "folow", "followup", "up", "recap", "summary", "wrap", "debrief", "post", "after", "notes", "next", "steps", "action", "actions", "items", "decisions", "decision", "todos", "to", "do", "dos", "tasks", "owners", "points", "point", "key", "main", "highlights", "takeaways", "what", "who", "thanks", "thank", "you", "outcomes", "outcome", "results", "conclusions", "agreements", "minutes"]
    private static let verbs: Set<String> = ["send", "write", "draft", "share", "make", "prepare", "go", "be", "sent"]
    /// A message that the follow-up email is not, or a limit on it.
    private static let contentWords: Set<String> = [
        "say", "says", "said", "tell", "explain", "ask", "asks", "decline", "declines", "reject", "refuse", "apology", "apologize", "apologise", "sorry",
        "remind", "reminder", "chase", "nudge", "intro", "introduce", "introduction", "connect", "escalate", "escalation", "request", "reply", "respond",
        "response", "forward", "fwd", "confirm", "invite", "invitation", "complain", "complaint", "warn", "announce", "congratulate", "negotiate",
        "propose", "proposal", "pitch", "only", "nothing", "except", "excluding", "exclude", "without", "don't", "dont", "not", "no", "never", "but",
        "keep", "words", "word", "sentences", "sentence", "lines", "paragraph", "paragraphs", "bullet", "bullets", "missed", "absent", "outside",
        "external", "formal", "informal", "casual", "funny", "humorous", "firm", "stern", "angry", "harsh", "cheerful", "enthusiastic", "sarcastic",
        "apologetic", "urgent", "persuasive", "friendly", "warm", "cold", "rude", "strong", "tone", "style", "language", "translate", "translated",
        "english", "hindi", "hinglish", "spanish", "french", "german", "italian", "portuguese", "japanese", "chinese", "mandarin", "korean",
        "arabic", "russian", "dutch", "tamil", "telugu", "marathi", "bengali", "gujarati", "kannada", "urdu", "punjabi", "malayalam", "turkish",
        "polish", "swedish", "politely", "nicely", "formally", "informally", "casually", "firmly", "gently", "strongly", "warmly", "sternly", "harshly",
    ]
    private static let allowedGerunds: Set<String> = ["joining", "attending", "coming", "summarizing", "summarising", "covering", "including", "listing", "recapping", "thanking", "following", "meeting", "outlining", "highlighting", "morning", "evening", "everything"]
    private static let receiverWords: Set<String> = ["to", "for", "cc", "bcc", "with", "about", "regarding", "re", "on", "from", "into", "email", "emails", "mail", "e", "send", "write", "draft"]

    private static func hasOwnContent(_ words: [String], people: Set<String>) -> Bool {
        for (index, word) in words.enumerated() {
            if contentWords.contains(word) {
                return true
            }
            if word.hasSuffix("ing"), word.count > 5, !allowedGerunds.contains(word) {
                return true
            }
            // "Sarah's email", but "Monday's standup" and "the team's notes"
            if word.hasSuffix("'s"), !determiners.contains(base(word)), !people.contains(base(word)),
               words.dropFirst(index + 1).first.map(meetingWords.contains) != true {
                return true
            }
            // "an email that says no", but "the people that joined"
            if ["that", "which"].contains(word), index > 0, mailWords.contains(words[index - 1]) || partWords.contains(words[index - 1]),
               let next = words.dropFirst(index + 1).first, !["i", "we", "you"].contains(next) {
                return true
            }
            guard receiverWords.contains(word), let head = words.dropFirst(index + 1).map(base).first(where: { !determiners.contains($0) }) else { continue }
            let known = people.contains(head) || meetingWords.contains(head) || partWords.contains(head) || mailWords.contains(head) || verbs.contains(head)
                || receiverWords.contains(head) || openingWords.contains(head) || allowedGerunds.contains(head) || ["out", "around", "via", "by", "as", "in", "and", "w"].contains(head)
            if !known {
                return true
            }
        }
        return false
    }

    /// "team" of "team's".
    private static func base(_ word: String) -> String {
        word.hasSuffix("'s") ? String(word.dropLast(2)) : word
    }
}
