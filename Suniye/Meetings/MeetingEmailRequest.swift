import Foundation

/// A question that asks for the follow-up email of the meeting: "Write a
/// follow-up email.", "can you draft a quick recap email for the team?". The
/// Follow-up Email sheet answers it. An email with its own receiver, topic,
/// content, tone, length or language ("Write an email to Marcus about the
/// battery", "Draft an email that says no") is no such request. English
/// only.
enum MeetingEmailRequest {
    /// `onlyOther`: the name of the one other person of the meeting, whom
    /// the email goes to. "Write a follow-up email to Lena" asks for the
    /// follow-up email when Lena is that person.
    static func matches(_ question: String, onlyOther: String?) -> Bool {
        let names = Set(onlyOther.map { $0.lowercased().split(separator: " ").map(String.init) } ?? [])
        guard !asksAQuestion(question) else { return false }
        let words = question.replacing(/\b[fF]\/[uU]\b/, with: "follow up").split { !($0.isLetter || $0.isNumber || $0 == "'") }.map { $0.lowercased() }
        let request = Array(words.drop { openingWords.contains($0) || fillerWords.contains($0) })
        guard asksForEmail(request, names: names), !isAnotherEmail(request) else { return false }
        return !hasOwnContent(request, people: peopleWords.union(names)) && !hasOwnReceiver(request, names: names) && !hasOwnTopic(request)
    }

    /// "Follow-up email: when is it due?", "Write a follow-up email. What
    /// did we decide?", "The follow-up email was sent?", "Can you draft the
    /// follow-up? Could you include who owns the tasks?"; but "Can you send
    /// the usual follow-up?" asks for it.
    private static func asksAQuestion(_ question: String) -> Bool {
        // Each clause that ends in "?", with the words after the last "?" left out.
        let clauses = question.split { ".!:;\n".contains($0) }
            .flatMap { $0.split(separator: "?", omittingEmptySubsequences: false).dropLast() }
            .map { $0.lowercased().split { !($0.isLetter || $0 == "'") }.map(String.init).drop { fillerWords.contains($0) || politeWords.contains($0) } }
            .filter { !$0.isEmpty }
        return clauses.enumerated().contains { index, words in
            let first = words[words.startIndex]
            // Only the first question can be a request: "Can you draft it?"
            guard index == 0 else { return true }
            if modals.contains(first) {
                return !words.dropFirst().prefix(1).contains(where: ["you", "u"].contains)
            }
            return questionWords.contains(first) || !writingVerbs.contains(first) && !sendingVerbs.contains(first) && !["i", "we", "i'd"].contains(first)
        }
    }

    private static let fillerWords = list("hi hey just")
    private static let politeWords = list("please pls plz kindly")
    private static let questionWords = list("what whats what's who whom whose who's when where why how which did does do is are was were has have had should shall am")
    private static let modals = list("can could will would shall should might must")

    /// An email that exists: "the email we discussed".
    private static func isAnotherEmail(_ words: [String]) -> Bool {
        words.indices.contains { index in
            guard mailWords.contains(words[index]) else { return false }
            let after = words.dropFirst(index + 1).drop(while: ["that", "which", "we", "i", "you", "they"].contains)
            return after.first.map(pastVerbs.contains) == true
        }
    }

    private static let pastVerbs = list("discussed agreed")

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
            return !isVerb && !peopleWords.contains(next) && !names.contains(next)
        }
    }

    /// "about the deadline": the email is about one thing. "about the
    /// meeting" and "about what we decided" are the whole meeting.
    private static func hasOwnTopic(_ words: [String]) -> Bool {
        words.indices.contains { index in
            guard words[index] == "about" || words[index] == "on" && index > 0 && mailWords.union(["up", "followup"]).contains(words[index - 1]) else { return false }
            let lead = words.dropFirst(index + 1).prefix(while: determiners.contains)
            let phrase = words.dropFirst(index + 1 + lead.count).prefix { !receiverWords.union(["and", "who", "that", "which"]).contains($0) }
            // "about Monday" is a topic; "about the Monday meeting" is the meeting.
            if words[index] == "about", let day = lead.last, weekdays.contains(day), phrase.first.map(meetingWords.contains) != true {
                return true
            }
            guard let next = phrase.first, next != "everything" else { return false }
            if ["what", "how"].contains(next), phrase.dropFirst().prefix(2).contains(where: ["we", "discussed", "decided", "agreed"].contains) {
                return false
            }
            return !phrase.allSatisfy { meetingWords.contains($0) || partWords.contains($0) || determiners.contains($0) }
        }
    }

    // MARK: - An email

    private static let mailWords = list("email emial mail")
    private static let writingVerbs = list("write draft compose prepare make put do turn generate shoot")
    private static let kindWords = list("follow recap summary post notes minutes")
    private static let sendingVerbs = list("send")
    private static let startWords = list("thank e create")

    /// A mail word, "follow up" after a writing verb ("make the follow-up"),
    /// "send everyone a summary", or "summarize the meeting in an email". A
    /// request starts with a verb that makes the email, or with the email:
    /// "Marcus will send the follow-up email" and "list the emails we need
    /// to send" are other things.
    private static func asksForEmail(_ words: [String], names: Set<String>) -> Bool {
        guard let verb = words.first, !(verb == "do" && words.dropFirst().first.map(["i", "we", "you", "they"].contains) == true) else { return false }
        let hasMail = words.contains(where: mailWords.contains)
        // "Summarize the meeting in an email", but not "Summarize the meeting email"
        if ["summarize", "summarise"].contains(verb) {
            let rest = words.dropFirst().drop(while: determiners.contains)
            guard let object = rest.first, meetingWords.contains(object) else { return false }
            let output = rest.dropFirst().drop { peopleWords.contains($0) || determiners.contains($0) || ["for", "to"].contains($0) }
            return output.first.map(["in", "as", "into", "via", "by"].contains) == true
                && output.dropFirst().first { !determiners.contains($0) }.map(mailWords.contains) == true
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
        return followUp || sendingVerbs.contains(verb) && words.contains(where: ["recap", "summary", "notes", "minutes"].contains)
    }

    // MARK: - Own receiver, topic or content

    /// Words before the request: "Hi, can you please help me to".
    private static let openingWords = list("please pls plz kindly can could would will you u i i'd want need like to help me appreciate it if")
    /// Words that change nothing, like "the": the follow-up email is short
    /// and professional already.
    private static let determiners = list("the a an all this one of today's today whole same normal standard short quick professional").union(weekdays)
    private static let weekdays = list("monday tuesday wednesday thursday friday")
    private static let peopleWords = list("everyone everybody all attendees attendee attendes participants participant team group folks members people them us whoever")
    private static let meetingWords = list("meeting call session sync standup discussion mtg here huddle handover kickoff review interview invite planning")
    /// What a follow-up email holds anyway.
    private static let partWords = list("folow followup up recap wrap after next steps action actions items decisions todos dos tasks owners points key main takeaways what thanks outcomes outcome agreements open")
    private static let verbs = list("share go be sent summarize summarise")
    private static let allowedGerunds = list("joining attending summarizing summarising covering listing recapping thanking")
    private static let receiverWords = list("to for with about regarding on from into")
    private static let linkWords = list("and n that in by as via out w there joined attended came agreed decided discussed covered we always usually normally usual format ready owns deadlines due dates thx much so before end day together include content needful present owes comes goes happens asap advance decide stuff pending message")

    /// "has" stays unknown: "everyone who has action items" is not everyone.
    private static let known: Set<String> = mailWords.union(writingVerbs).union(kindWords).union(sendingVerbs)
        .union(questionWords.subtracting(["has", "have", "had"])).union(openingWords).union(determiners).union(peopleWords).union(meetingWords).union(partWords).union(verbs)
        .union(allowedGerunds).union(receiverWords).union(linkWords).union(startWords)

    /// A word that the rules do not know is the request's own content: "email
    /// the client the recap", "a budget recap email", "in Spanish". A word of
    /// the meeting's name is no content: "the recap of today's quarterly
    /// budget review".
    private static func hasOwnContent(_ words: [String], people: Set<String>) -> Bool {
        words.indices.contains { index in
            let word = words[index]
            // "Email everyone that the meeting moved", "so everyone is ready"
            if ["that", "so"].contains(word), let next = words.dropFirst(index + 1).first,
               determiners.contains(next) || peopleWords.contains(next) || meetingWords.contains(next) {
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
            return !known.contains(word) && !people.contains(word) && !namesTheMeeting(words, at: index)
        }
    }

    /// The word stands in a run of at most three words before a meeting
    /// word, after a determiner or a word that starts the meeting's name.
    private static func namesTheMeeting(_ words: [String], at index: Int) -> Bool {
        guard let head = words[index...].prefix(4).firstIndex(where: meetingWords.contains), head > index,
              words[index..<head].allSatisfy({ !known.contains($0) && !otherMeetingWords.contains($0) || determiners.contains($0) || peopleWords.contains($0) || meetingWords.contains($0) }) else { return false }
        let before = words[..<index].reversed().drop { !meetingNameStarts.contains($0) && (!known.contains($0) || determiners.contains($0)) }
        return before.first.map(meetingNameStarts.contains) == true
    }

    private static let meetingNameStarts = list("from of after for in")
    /// "for the upcoming review", "of last week's sync": another meeting.
    private static let otherMeetingWords = list("next last upcoming previous tomorrow tomorrow's other second")

    private static func list(_ text: String) -> Set<String> {
        Set(text.split(separator: " ").map(String.init))
    }
}
