import Foundation

/// The one time of a question in German, Spanish, French, Hindi or
/// Hinglish: "letzte Woche", "el 21 de enero", "पिछले हफ्ते", "last week
/// ki". These rules find it, and its days come from the English code. The
/// question then reads as its English text when that text names the same
/// days.
///
/// Nil when the question names no such time, names two, or has words that
/// can make it another time: "kal" (yesterday and tomorrow), a future or a
/// limit ("nächste", "hasta", "तक", "avant"), a part of the time ("Anfang",
/// "la deuxième quinzaine de"), a "since" that is not a part of the time
/// ("seit letzter Woche"), a range of days ("du 5 au 9 janvier"), the week of
/// a day ("la semana del 12 de enero"), or a year. Nil too for a month or a
/// date whose next time is nearer than its last one: in February, "im März".
struct MeetingForeignTime {
    /// A question in English with the days of the time.
    struct English {
        let text: String
        /// The report that `text` asks for, by the English sentence forms.
        let report: MeetingReportTime?
        /// The question in its own language without its time: "Was ist
        /// passiert?" for "Was ist letzte Woche passiert?". Nil when the
        /// rest asks nothing ("Und letzte Woche?") and when the question
        /// names a part of a day ("heute Morgen"), which no interval holds.
        let withoutTime: String?

        /// The words that the rules of Ask your meetings read, as for an
        /// English question: a report without its time.
        var rules: String { report?.question ?? text }
    }

    static let outputTokens = 64

    let interval: DateInterval
    private let withoutTime: String?

    init?(in question: String, now: Date, calendar: Calendar) {
        let whole = NSRange(question.startIndex..., in: question)
        guard !Self.isEnglish(question), !Self.unclear.contains(where: { $0.firstMatch(in: question, range: whole) != nil }) else { return nil }
        let matched = Self.forms.flatMap { form in
            form.pattern.matches(in: question, range: whole).compactMap { match -> (range: Range<String.Index>, english: String)? in
                guard let range = Range(match.range, in: question), let english = form.english(Groups(text: question, match: match)) else { return nil }
                return (range, english)
            }
        } + Self.hinglish(in: question, now: now, calendar: calendar)
        let found = matched.map { Self.joined($0, weekdays: matched, in: question) }
        let times = found.filter { time in
            !found.contains { $0.range != time.range && $0.range.lowerBound <= time.range.lowerBound && time.range.upperBound <= $0.range.upperBound }
        }
        guard let time = times.first, times.allSatisfy({ $0.range.overlaps(time.range) }),
              !times.contains(where: { Self.isPart($0.range, of: question) || Self.isAfterSince($0, in: question) }) else { return nil }
        let rest = Self.removing(times.dropFirst().map(\.range).reduce(time.range) { min($0.lowerBound, $1.lowerBound) ..< max($0.upperBound, $1.upperBound) }, from: question)
        let asks = rest.matches(of: /[\p{L}\p{M}]+/).contains { !Self.joining.contains($0.output.lowercased()) }
        withoutTime = asks && Self.partOfDay.firstMatch(in: question, range: whole) == nil ? rest : nil

        if let dates = MeetingDateWords(in: time.english, now: now, calendar: calendar) {
            interval = dates.interval
        } else if MeetingTime.all(in: time.english, now: now, calendar: calendar).allSatisfy(\.isNearest),
                  let report = MeetingReportTime(in: "What did we discuss \(time.english)?", now: now, calendar: calendar) {
            interval = report.interval
        } else {
            return nil
        }
    }

    /// `text` without `range` and the space before it, or after it at the start.
    private static func removing(_ range: Range<String.Index>, from text: String) -> String {
        var range = range
        if range.lowerBound > text.startIndex, text[text.index(before: range.lowerBound)].isWhitespace {
            range = text.index(before: range.lowerBound) ..< range.upperBound
        } else if range.upperBound < text.endIndex, text[range.upperBound].isWhitespace {
            range = range.lowerBound ..< text.index(after: range.upperBound)
        }
        return text.replacingCharacters(in: range, with: "")
    }

    /// Words that ask nothing alone: "Und im?" from "Und im letzten Monat?".
    private static let joining: Set = [
        "und", "in", "im", "am", "an", "aus", "von", "vom", "der", "die", "dem", "den",
        "y", "lo", "en", "de", "del", "et", "au", "du", "d",
        "और", "का", "की", "के", "को", "में", "से", "aur", "ka", "ki", "ke", "ko", "mein", "me", "se",
    ]

    private static let partOfDay = try! NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{M}])(?:(?:morgen|vormittag|mittag|nachmittag|abend|nacht)s?|fr[üu]h|ma[ñn]ana|mediod[ií]a|tarde|noche|matin(?:[ée]e)?|midi|soir(?:[ée]e)?|nuit|सुबह|दोपहर|शाम|रात|subah|dopahar|shaam|sham|raat|morning|afternoon|evening|night)(?![\\p{L}\\p{M}])",
        options: .caseInsensitive
    )

    /// "What did we decide about the Cinco de Mayo campaign?": a name of
    /// another language in an English question. A question in Hinglish can
    /// read as English, so Hindi letters, two Hindi words or a postposition
    /// keep it. One word can be a name ("Diya"), and "me" is English too.
    private static func isEnglish(_ question: String) -> Bool {
        MeetingLibraryCheck.languages(of: question)[.english] ?? 0 >= 0.9 && !question.contains(/[\p{L}--\p{Script=Latin}]/)
            && question.matches(of: hinglishWords).count < 2 && !question.matches(of: postposition).contains { $0.output.word != "me" }
    }

    private static let weekdayNames = Set(germanWeekdays.map(\.english))

    private static func isWeekday(_ english: String) -> Bool {
        weekdayNames.contains(String(english.split(separator: " ").last ?? ""))
    }

    /// A date with the weekday next to it: "vendredi 23 janvier", "desde el
    /// lunes 19 de enero". The English code checks that the weekday is the
    /// one of the date.
    private static func joined(_ time: (range: Range<String.Index>, english: String), weekdays: [(range: Range<String.Index>, english: String)], in text: String) -> (range: Range<String.Index>, english: String) {
        guard time.english.contains(where: \.isNumber), let weekday = weekdays.first(where: { isWeekday($0.english) && adjacent($0.range, time.range, in: text) }) else { return time }
        let range = min(weekday.range.lowerBound, time.range.lowerBound) ..< max(weekday.range.upperBound, time.range.upperBound)
        let lead = weekday.english.hasPrefix("since ") || time.english.hasPrefix("since ") ? "since" : "on"
        let date = time.english.split(separator: " ", maxSplits: 1).last.map(String.init) ?? time.english
        return (range, "\(lead) \(weekday.english.split(separator: " ").last ?? "") \(date)")
    }

    /// "seit letzter Woche", "पिछले हफ्ते से": a "since" that the forms did
    /// not take. The model can leave it out of the English text, and then
    /// the days are the same.
    private static func isAfterSince(_ time: (range: Range<String.Index>, english: String), in text: String) -> Bool {
        guard !time.english.hasPrefix("since ") else { return false }
        let isGap = { (character: Character) in character.isWhitespace || character.isPunctuation }
        let before = text[..<time.range.lowerBound].split(whereSeparator: isGap).last?.lowercased()
        let after = text[time.range.upperBound...].split(whereSeparator: isGap).first?.lowercased()
        return ["seit", "desde", "depuis", "since"].contains(before ?? "") || ["से", "se"].contains(after ?? "")
    }

    /// Words that make a time a part of a larger one: "la seconde quinzaine de
    /// décembre", "22 दिसंबर वाले हफ्ते", "December ka last hafta".
    private static let parts: Set = [
        "hälfte", "haelfte", "halfte", "anfang", "anfangs", "beginn", "mitte", "ende", "endes", "woche", "wochenende", "kw", "kalenderwoche",
        "mitad", "quincena", "principio", "principios", "inicio", "inicios", "comienzo", "comienzos", "mediados", "medio", "final", "finales", "fin", "semana", "finde",
        "moitié", "moitie", "quinzaine", "début", "debut", "milieu", "semaine", "week-end",
        "आधा", "आधे", "आधी", "हिस्सा", "हिस्से", "उत्तरार्ध", "पूर्वार्ध", "शुरू", "शुरुआत", "आरंभ", "बीच", "मध्य", "आखिर", "आखिरी", "अंत", "अंतिम",
        "हफ्ता", "हफ्ते", "हफ़्ता", "हफ़्ते", "सप्ताह", "सप्ताहांत", "पखवाड़ा", "पखवाड़े",
        "half", "aadha", "aadhe", "aadhi", "hissa", "hisse", "shuru", "start", "starting", "beginning", "beech", "bich", "mid", "middle", "end", "ending",
        "aakhir", "aakhri", "week", "weekend", "hafta", "hafte", "haftey", "fortnight",
    ]
    /// The ends of German compounds: "Monatsende", "Dezemberhälfte".
    private static let partEnds = ["hälfte", "anfang", "mitte", "ende", "woche"]

    /// One of the three words before or after `range` is a word of `parts`.
    private static func isPart(_ range: Range<String.Index>, of text: String) -> Bool {
        let words = text.matches(of: /[\p{L}\p{M}\-]+/).map { (range: $0.range, word: String(text[$0.range]).lowercased()) }
        let before = words.filter { $0.range.upperBound <= range.lowerBound }.suffix(3)
        let after = words.filter { $0.range.lowerBound >= range.upperBound }.prefix(3)
        return (before + after).contains { word in
            parts.contains(word.word) || partEnds.contains { word.word.count > $0.count && word.word.hasSuffix($0) }
        }
    }

    /// Only a comma or an article is between the two: "Freitag, den 23. Januar".
    private static func adjacent(_ one: Range<String.Index>, _ other: Range<String.Index>, in text: String) -> Bool {
        let gap = one.upperBound <= other.lowerBound ? text[one.upperBound ..< other.lowerBound] : other.upperBound <= one.lowerBound ? text[other.upperBound ..< one.lowerBound] : nil
        return gap?.wholeMatch(of: /[\s,]*(?:(?:le|el|den|der|am)\s+)?/.ignoresCase()) != nil
    }

    /// `question` in English, when it is in another language and the English
    /// text names the days of its time. Nil when the model gives no reply:
    /// then the question goes on as the user wrote it.
    static func english(of question: String, model: MeetingSummaryModel, now: Date, calendar: Calendar) async throws -> English? {
        guard let time = MeetingForeignTime(in: question, now: now, calendar: calendar) else { return nil }
        let reply = try await MeetingAnswerWriter.words(for: request(question), model: model)
        let english = reply.flatMap { time.english(fromReply: $0, now: now, calendar: calendar) }
        AppLogger.shared.log(.info, "meeting library ask reads a question of another language inEnglish=\(english != nil)")
        return english
    }

    /// `question`, of another language, in English on one line.
    static func request(_ question: String) -> MeetingSummaryRequest {
        MeetingSummaryRequest(
            kind: .inEnglish,
            instructions: "You translate a question that a user asks about their recorded meetings into English. Keep its meaning and its words of time, and write only the English question on one line.",
            input: """
            Question: Was haben wir letzten Dienstag beschlossen?
            English: What did we decide last Tuesday?

            Question: ¿Cuál es el presupuesto para marzo?
            English: What is the budget for March?

            Question: Qu'est-ce qui a été dit le 12 janvier ?
            English: What was said on 12 January?

            Question: पिछले हफ्ते की मीटिंग्स का सारांश दो
            English: Give me a summary of last week's meetings

            Question: \(question)
            English:
            """
        )
    }

    /// The question in English, `reply` of the model, when it names the days
    /// of this time: as a report by the English sentence forms, "What did we
    /// decide on 21 January?", or with the date words of `MeetingDateWords`,
    /// "What did we agree with the client last week?". Nil for other days, or
    /// for no such time: "What is the budget for January?".
    func english(fromReply reply: String, now: Date, calendar: Calendar) -> English? {
        // A model can repeat the label, or write more lines.
        let text = reply.split(whereSeparator: \.isNewline).first.map { String($0).replacing(/^\s*(?:english:\s*)?/.ignoresCase(), with: "") } ?? ""
        if let report = MeetingReportTime(in: text, now: now, calendar: calendar) {
            return report.interval == interval ? English(text: text, report: report, withoutTime: withoutTime) : nil
        }
        // "What happened in December and last week?" names two times. "Jan" in "What did Jan say last week?" is a person.
        let others = MeetingTime.all(in: text, now: now, calendar: calendar).filter {
            $0.kind != .name || text[..<$0.range.lowerBound].contains(/\b(?:in|during|since|after|before|from|of) $/.ignoresCase())
        }
        guard others.isEmpty else { return nil }
        return MeetingDateWords(in: text, now: now, calendar: calendar)?.interval == interval ? English(text: text, report: nil, withoutTime: withoutTime) : nil
    }

    // MARK: - Words

    private typealias Words = [(word: String, english: String)]

    private static let germanWeekdays: Words = [("montag", "Monday"), ("dienstag", "Tuesday"), ("mittwoch", "Wednesday"), ("donnerstag", "Thursday"), ("freitag", "Friday"), ("samstag", "Saturday"), ("sonnabend", "Saturday"), ("sonntag", "Sunday")]
    private static let spanishWeekdays: Words = [("lunes", "Monday"), ("martes", "Tuesday"), ("miércoles", "Wednesday"), ("jueves", "Thursday"), ("viernes", "Friday"), ("sábado", "Saturday"), ("domingo", "Sunday")]
    private static let frenchWeekdays: Words = [("lundi", "Monday"), ("mardi", "Tuesday"), ("mercredi", "Wednesday"), ("jeudi", "Thursday"), ("vendredi", "Friday"), ("samedi", "Saturday"), ("dimanche", "Sunday")]
    private static let hindiWeekdays: Words = [("सोमवार", "Monday"), ("मंगलवार", "Tuesday"), ("बुधवार", "Wednesday"), ("गुरुवार", "Thursday"), ("बृहस्पतिवार", "Thursday"), ("शुक्रवार", "Friday"), ("शनिवार", "Saturday"), ("रविवार", "Sunday")]
    private static let hinglishWeekdays: Words = [
        ("somvar", "Monday"), ("somwar", "Monday"), ("mangalvar", "Tuesday"), ("mangalwar", "Tuesday"), ("budhvar", "Wednesday"), ("budhwar", "Wednesday"),
        ("guruvar", "Thursday"), ("guruwar", "Thursday"), ("shukravar", "Friday"), ("shukrawar", "Friday"), ("shanivar", "Saturday"), ("shaniwar", "Saturday"),
        ("ravivar", "Sunday"), ("raviwar", "Sunday"), ("itvaar", "Sunday"), ("itwar", "Sunday"),
    ]

    private static let englishMonths = MeetingTime.months.map { $0.prefix(1).uppercased() + $0.dropFirst() }
    private static func months(_ words: [String]) -> Words {
        words.enumerated().flatMap { index, forms in forms.split(separator: "|").map { (String($0), englishMonths[index]) } }
    }
    private static let germanMonths = months(["januar|jänner", "februar", "märz", "april", "mai", "juni", "juli", "august", "september", "oktober", "november", "dezember"])
    private static let spanishMonths = months(["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre|setiembre", "octubre", "noviembre", "diciembre"])
    private static let frenchMonths = months(["janvier", "février", "mars", "avril", "mai", "juin", "juillet", "août", "septembre", "octobre", "novembre", "décembre"])
    private static let hindiMonths = months(["जनवरी", "फरवरी|फ़रवरी", "मार्च", "अप्रैल", "मई", "जून", "जुलाई", "अगस्त", "सितंबर|सितम्बर", "अक्टूबर|अक्तूबर", "नवंबर|नवम्बर", "दिसंबर|दिसम्बर"])

    /// Names that are also English words or names: "What did Domingo say?",
    /// "Notes from April", "Who brought the mayo?", "Mardi Gras". They count
    /// only after a word of their language.
    private static let shared: Set = ["april", "august", "september", "november", "juli", "mars", "mai", "mayo", "julio", "abril", "domingo", "mardi"]

    private static func isFrench(_ text: String) -> Bool {
        french.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// "hier" is yesterday in French and "here" in German.
    private static let french = try! NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{M}])(?:qu|que|quoi|nous|avons|été|est|les|des|du|le|la|dit|fait|j|c|d)(?![\\p{L}\\p{M}])",
        options: .caseInsensitive
    )

    /// 1 to 4, as the words of a count of days or weeks.
    private static let counts: [String: Int] = [
        "ein": 1, "eine": 1, "einer": 1, "einem": 1, "zwei": 2, "drei": 3, "vier": 4,
        "un": 1, "una": 1, "dos": 2, "tres": 3, "cuatro": 4, "une": 1, "deux": 2, "trois": 3, "quatre": 4,
        "एक": 1, "दो": 2, "तीन": 3, "चार": 4, "ek": 1, "do": 2, "teen": 3, "char": 4, "chaar": 4,
    ]

    /// "dernière" also finds "derniere": people often type no accents.
    private static func letters(_ word: String) -> String {
        let marks: [Character: String] = ["a": "aáàâä", "e": "eéèêë", "i": "iíîï", "o": "oóôö", "u": "uúùûü", "n": "nñ", "c": "cç"]
        return word.lowercased().map { character in
            let plain = String(character).folding(options: .diacriticInsensitive, locale: nil).first ?? character
            return marks[plain].map { "[\($0)]" } ?? NSRegularExpression.escapedPattern(for: String(character))
        }.joined().replacing(" ", with: "\\s+").replacing("\\-", with: "[- ]?")
    }

    private static func alternatives(_ words: Words, group: String = "?<name>") -> String {
        "(" + group + words.sorted { $0.word.count > $1.word.count }.map { letters($0.word) }.joined(separator: "|") + ")"
    }

    private static func englishName(of name: String, in words: Words) -> String? {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return words.first { $0.word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) == folded }?.english
    }

    // MARK: - Forms

    private struct Groups {
        let text: String
        let match: NSTextCheckingResult

        subscript(_ name: String) -> String? {
            Range(match.range(withName: name), in: text).map { String(text[$0]) }
        }
    }

    private typealias Form = (pattern: NSRegularExpression, english: (Groups) -> String?)

    /// Latin words need their own word edges; Devanagari ones need a space
    /// or the end of the text after them, because a vowel sign is a mark.
    private static func form(_ pattern: String, _ english: @escaping (Groups) -> String?) -> Form {
        (try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{M}])(?:" + pattern + ")(?![\\p{L}\\p{M}])", options: .caseInsensitive), english)
    }

    /// `name` of `words`, when a word before it shows the language, or when
    /// it is no English word.
    private static func named(_ group: Groups, _ words: Words, prefix: String = "", context: Bool) -> String? {
        guard let name = group["name"], let english = englishName(of: name, in: words) else { return nil }
        guard context || !shared.contains(name.lowercased()) else { return nil }
        return prefix + english
    }

    /// `context`: a word or a mark of the language, for a month that is
    /// also an English one: "am 3. November", not "on 3 November".
    private static func dayOf(_ group: Groups, _ months: Words, context: Bool = true) -> String? {
        guard let day = group["day"].flatMap({ Int($0) }), (1 ... 31).contains(day), let month = named(group, months, context: context) else { return nil }
        return (group["since"] == nil ? "on " : "since ") + "\(day) \(month)"
    }

    /// "am 15.12.", "le 23/01"
    private static func numeric(_ group: Groups) -> String? {
        guard let day = group["day"].flatMap({ Int($0) }), (1 ... 31).contains(day), let month = group["month"].flatMap({ Int($0) }), (1 ... 12).contains(month) else { return nil }
        return (group["since"] == nil ? "on " : "since ") + "\(day) \(englishMonths[month - 1])"
    }

    private static func ago(_ group: Groups, unit: (String) -> String) -> String? {
        guard let count = group["count"].flatMap({ Int($0) ?? counts[$0.lowercased()] }), let word = group["unit"] else { return nil }
        return "\(count) \(unit(word.lowercased()))\(count == 1 ? "" : "s") ago"
    }

    private static let day = "(?<day>[0-9]{1,2})"

    /// "on ", "last ", "since " or "since last ". `names`: the groups of the
    /// form that mean "last".
    private static func lead(_ group: Groups, since: Bool = false, _ names: String...) -> String {
        let last = names.contains { group[$0] != nil }
        return since ? (last ? "since last " : "since ") : (last ? "last " : "on ")
    }

    private static let forms: [Form] = {
        let deMonth = alternatives(germanMonths), esMonth = alternatives(spanishMonths), frMonth = alternatives(frenchMonths), hiMonth = alternatives(hindiMonths)
        let deDay = alternatives(germanWeekdays), esDay = alternatives(spanishWeekdays), frDay = alternatives(frenchWeekdays), hiDay = alternatives(hindiWeekdays), rhDay = alternatives(hinglishWeekdays)
        let count = "(?<count>[0-9]{1,2}|" + counts.keys.sorted { $0.count > $1.count }.map(letters).joined(separator: "|") + ")"
        let hindiWeek = "(?:हफ़?्त[ेा]|सप्ताह|week)", hindiMonth = "(?:महीन[ेा]|month)"
        let hinglishWeek = "(?:hafte|hafta|haftey|week)", hinglishMonth = "(?:mahine|mahina|month)"
        return [
            // "am 21. Januar", "el 21 de enero", "le 3 janvier", "5 जनवरी को"
            form("(?:(?<since>seit) (?:dem )?|(?<context>am |vom ))?\(day)(?<dot>\\.)? ?\(deMonth)") { dayOf($0, germanMonths, context: $0["since"] != nil || $0["context"] != nil || $0["dot"] != nil) },
            form("(?:(?<since>desde) )?(?:el )?\(day) de \(esMonth)") { dayOf($0, spanishMonths) },
            form("(?:(?<since>depuis) )?(?:le )?\(day)(?:er)? \(frMonth)") { dayOf($0, frenchMonths) },
            form("\(day) \(hiMonth)(?: (?:को|(?<since>से)))?") { dayOf($0, hindiMonths) },
            form("(?:(?<since>seit|desde|depuis) (?:dem |el |le )?|am |vom |el |le |du )\(day)[./](?<month>[0-9]{1,2})\\.?(?![0-9])") { numeric($0) },

            // "seit Montag", "desde el lunes", "depuis lundi", "सोमवार से", "somvar se"
            form("seit (?:dem |(?<last>letztem |vergangenem ))?\(deDay)") { named($0, germanWeekdays, prefix: lead($0, since: true, "last"), context: true) },
            form("seit (?:dem )?\(deMonth)") { named($0, germanMonths, prefix: "since ", context: true) },
            form("desde (?:el )?(?<last>pasado )?\(esDay)(?<last2> pasado)?") { named($0, spanishWeekdays, prefix: lead($0, since: true, "last", "last2"), context: true) },
            form("desde \(esMonth)") { named($0, spanishMonths, prefix: "since ", context: true) },
            form("depuis (?:le )?\(frDay)(?<last> dernier)?") { named($0, frenchWeekdays, prefix: lead($0, since: true, "last"), context: true) },
            form("depuis \(frMonth)") { named($0, frenchMonths, prefix: "since ", context: true) },
            form("(?<last>पिछल[ेा] )?\(hiDay) से") { named($0, hindiWeekdays, prefix: lead($0, since: true, "last"), context: true) },
            form("\(hiMonth) से") { named($0, hindiMonths, prefix: "since ", context: true) },
            form("(?<last>pich?hl[ea] )?\(rhDay) se") { named($0, hinglishWeekdays, prefix: lead($0, since: true, "last"), context: true) },

            // "vor zwei Wochen", "hace dos semanas", "il y a deux semaines", "दो हफ्ते पहले", "do hafte pehle"
            form("vor \(count) (?<unit>wochen?|tag(?:en)?)") { ago($0) { $0.hasPrefix("w") ? "week" : "day" } },
            form("hace \(count) (?<unit>semanas?|d[ií]as?)") { ago($0) { $0.hasPrefix("s") ? "week" : "day" } },
            form("il y a \(count) (?<unit>semaines?|jours?)") { ago($0) { $0.hasPrefix("s") ? "week" : "day" } },
            form("\(count) (?<unit>\(hindiWeek)|दिन) पहले") { ago($0) { $0 == "दिन" ? "day" : "week" } },
            form("\(count) (?<unit>\(hinglishWeek)|din) (?:pehle|pahle)") { ago($0) { $0 == "din" ? "day" : "week" } },

            // today, yesterday, the day before yesterday
            form("heute|heutige[nmrs]?|hoy|aujourd(?:'|’| )?hui|ce matin|cet apr[èe]s-midi|esta ma[ñn]ana|आज|aaj") { _ in "today" },
            form("gestern|gestrige[nmrs]?|ayer") { _ in "yesterday" },
            form("hier") { isFrench($0.text) ? "yesterday" : nil },
            form("vorgestern|anteayer|antier|antes de ayer|avant[- ]hier") { _ in "the day before yesterday" },

            // this and last week and month
            form("diese[rn]? woche|esta semana|cette semaine|इस \(hindiWeek)|iss? (?:hafte|hafta|haftey)") { _ in "this week" },
            form("(?:letzte[rn]?|vorige[rn]?|vergangene[rn]?) woche|(?:la )?semana pasada|la pasada semana|(?:la )?semaine (?:derni[eè]re|pass[ée]e)|पिछल[ेा] \(hindiWeek)|pich?hl[ea] \(hinglishWeek)") { _ in "last week" },
            form("diese[nm]? monat|este mes|ce mois(?:[- ]ci)?|इस \(hindiMonth)|iss? (?:mahine|mahina)") { _ in "this month" },
            form("(?:letzte[nm]?|vorige[nm]?|vergangene[nm]?) monat|(?:el )?mes pasado|(?:le )?mois (?:dernier|pass[ée])|पिछल[ेा] \(hindiMonth)|pich?hl[ea] \(hinglishMonth)") { _ in "last month" },

            // "am Dienstag", "el pasado viernes", "mardi dernier", "मंगलवार को", "pichhle mangalvar"
            // "letzten Freitag" is "last Friday": on a Friday, the one before.
            form("(?<context>am |(?<last>letzten |vergangenen |vorigen ))?\(deDay)") { named($0, germanWeekdays, prefix: lead($0, "last"), context: $0["context"] != nil) },
            form("(?<context>el (?<last>pasado )?|(?<last2>pasado ))?\(esDay)(?<last3> pasado)?") { named($0, spanishWeekdays, prefix: lead($0, "last", "last2", "last3"), context: $0["context"] != nil) },
            form("(?<context>le )?\(frDay)(?<last> dernier)?") { named($0, frenchWeekdays, prefix: lead($0, "last"), context: $0["context"] != nil || $0["last"] != nil || isFrench($0.text)) },
            form("(?<last>पिछल[ेा] )?\(hiDay)(?: को)?") { named($0, hindiWeekdays, prefix: lead($0, "last"), context: true) },
            form("(?<last>pich?hl[ea] )?\(rhDay)(?: ko)?") { named($0, hinglishWeekdays, prefix: lead($0, "last"), context: true) },

            // "im Dezember", "en enero", "de décembre", "दिसंबर में"
            form("(?<context>im |vom |von |den |in )?\(deMonth)") { named($0, germanMonths, prefix: "in ", context: $0["context"].map { $0.lowercased() != "in " } ?? false) },
            form("(?<context>en |de |del )?\(esMonth)") { named($0, spanishMonths, prefix: "in ", context: $0["context"] != nil) },
            form("(?<context>en |de |d'|du |au mois de )?\(frMonth)") { named($0, frenchMonths, prefix: "in ", context: $0["context"] != nil) },
            form("\(hiMonth)(?: में)?") { named($0, hindiMonths, prefix: "in ", context: true) },
        ]
    }()

    /// Words that make the time unclear: the question then has no time.
    private static let unclear = [
        "kal|parso|parson|कल|परसों",
        // "desde hace dos semanas" is for two weeks, not two weeks ago.
        "desde hace",
        "n[äa]chste[nmrs]?|kommende[nmrs]?|bis|ab|pr[óo]xim[oa]s?|que viene|hasta|para|prochaine?s?|jusqu|pour|अगल[ेाी]|तक|agl[eai]|tak|ke liye",
        "anfang|ende|mitte|principios|finales|mediados|d[ée]but|fin|शुरू|शुरुआत|आखिर|आखिरी|aakhir|aakhri|aakhiri|shuru",
        // Before, after, between
        "vor (?:dem|der|den|letzte[rnm]?|vorige[rnm]?|vergangene[rnm]?|diese[rnm]?|\(alternatives(germanMonths, group: "?:"))|\(alternatives(germanWeekdays, group: "?:")))|nach|zwischen|antes del?(?! ?ayer)|despu[ée]s|entre|avant(?![- ]hier)|apr[èe]s(?!-midi)|se pehle|se pahle|ke pehle|ke pahle|से पहले|के पहले|ke baad|के बाद|baad|before|after|between",
        // A half, a fortnight, the first week of
        "h[äa]lfte|moiti[ée]|quinzaine|quincena|mitad|पखवाड़ा",
        "(?:erste|zweite|dritte|vierte|letzte)[nmr]? (?:woche|tage)n? (?:im|des|vom|von) \(alternatives(germanMonths, group: "?:"))",
        "(?:primer[ao]?|segund[ao]|tercer[ao]?|cuart[ao]|[úu]ltim[ao]s?) (?:semana|d[ií]as) de",
        "(?:premi[èe]re?s?|deuxi[èe]me|seconde?|troisi[èe]me|derni[èe]re?s?) (?:semaine|jours) (?:de|du|d')",
        "(?:pehl[aie]|pahl[aie]|dusr[aie]|doosr[aie]|first|second) (?:week|hafte|hafta)",
        "(?:पहल[ाीे]|दूसर[ाीे]) (?:हफ़?्त[ेा]|सप्ताह)",
        // Two days of a range: "du 5 au 9", "5 se 9", "vom 5. bis"
        "[0-9]{1,2}(?:\\.|er)? ?(?:-|–|bis|au|al|a|à|y|et|und|to|se|से|aur|and|&) ?(?:le |el |l')?(?:d[ií]a |jour |tag )?[0-9]{1,2}",
        // The week of a day: "Woche vom 12.", "la semaine du lundi 12"
        "(?:woche|semana|semaine|week|hafte|hafta|हफ़?्त[ेा]|सप्ताह)(?: [^ 0-9]+){0,3} [0-9]{1,2}",
        // A year: "2025", "05/01/26", "letztes Jahr", "el año pasado", "l'an dernier", "पिछले साल"
        "(?:19|20)[0-9]{2}",
        "[0-9]{1,2}[./][0-9]{1,2}[./][0-9]{2}",
        "jahr(?:e|es|en)?|a[ñn]os?|ann[ée]es?|l['’]an|un an|ans|साल|saal",
        "dies(?:e|en|er|em) \(alternatives(germanWeekdays, group: "?:"))|est[ea] \(alternatives(spanishWeekdays, group: "?:"))|ce \(alternatives(frenchWeekdays, group: "?:"))|इस \(alternatives(hindiWeekdays, group: "?:"))",
    ].map { try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{M}])(?:\($0))(?![\\p{L}\\p{M}])", options: .caseInsensitive) }
        // "mi-décembre"
        + [try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{M}])mi-(?=\\p{L})", options: .caseInsensitive)]

    // MARK: - Hinglish

    /// Lowercase: "the Tuesday SE sync" names a team.
    private static let postposition = /\s+(?<word>ki|ka|ke|ko|mein|me|se|wali|wale|wala)(?![\p{L}\p{M}])/
    private static let hinglishWords = /\b(?:kya|hua|hui|tha|thi|kaun|kaunse|kaunsi|batao|bataiye|saari|sab|sabhi|mein|kis|karo|kiya|diya|liya)\b/.ignoresCase()

    /// An English time right before a Hindi postposition: "last week ki",
    /// "december mein", "Monday ko". "May Ko" can be a name, and "Friday ko"
    /// counts only with one more Hindi word.
    private static func hinglish(in question: String, now: Date, calendar: Calendar) -> [(range: Range<String.Index>, english: String)] {
        let relative = MeetingDateWords.found(in: question).map { (range: $0.range, english: $0.words, kind: MeetingTime.Kind.adverb) }
        let others = MeetingTime.all(in: question, now: now, calendar: calendar).filter { $0.kind != .name && $0.kind != .year }.map { (range: $0.range, english: String(question[$0.range]), kind: $0.kind) }
        return (relative + others).compactMap { time in
            guard let match = question[time.range.upperBound...].prefixMatch(of: postposition) else { return nil }
            let word = match.output.word.lowercased()
            let lead = time.kind == .day || time.kind == .weekday ? "on " : time.kind == .period ? "in " : ""
            if word == "se" {
                return time.kind == .adverb ? nil : (time.range.lowerBound ..< match.range.upperBound, "since " + time.english)
            }
            if word == "ko", time.kind == .weekday, question.matches(of: hinglishWords).count < 2 {
                return nil
            }
            return (time.range.lowerBound ..< match.range.upperBound, lead + time.english)
        }
    }
}
