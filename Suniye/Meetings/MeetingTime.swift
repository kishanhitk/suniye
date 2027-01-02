import Foundation

/// A time in a text, and its days: "3 December", "early March", "the last 30
/// days". A time with no year is the newest one that has begun: "March" is
/// the last March. English only.
struct MeetingTime {
    /// The first moments of the first and of the last day.
    typealias Days = ClosedRange<Date>

    /// What a time looks like. It tells which words can stand around it.
    enum Kind: String {
        /// "3 December", "14/01/2026"
        case day
        /// "Friday", "the weekend"
        case weekday
        /// "March", "Q3", "the week of 1 December", "October to December"
        case period
        /// "2025"
        case year
        /// "May" and "Jan", which can also be a verb or a person
        case name
        /// "last quarter", "3 weeks ago", "between 8 and 12 December": needs no
        /// "in" or "on" before it
        case adverb
    }

    let range: Range<String.Index>
    let kind: Kind
    /// Nil for days that do not exist, as "31 April".
    let days: Days?
    /// The words mean no other time, as "last quarter" or "April 2025", or the
    /// next such time is further away: in February, "December" but not "April".
    /// On a Friday, "Friday" can also be today.
    let isNearest: Bool
    /// The words name the last day too: "20 December to 5 January".
    let hasEnd: Bool

    /// The times in `text`, without the ones that are a part of another: "3
    /// December 2025" holds a month and a year too.
    static func all(in text: String, now: Date, calendar: Calendar) -> [MeetingTime] {
        let clock = MeetingClock(now: now, calendar: calendar)
        let found = forms.flatMap { form in
            form.pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> MeetingTime? in
                guard let range = Range(match.range, in: text) else { return nil }
                let group = Groups(text: text, match: match)
                let words = text[range].lowercased()
                let days = form.days(group, clock)
                return MeetingTime(
                    range: range,
                    kind: names.contains(words.filter { $0 != "." }) ? .name : group["between"] == nil ? form.kind : .adverb,
                    days: days,
                    isNearest: words != clock.weekday(of: clock.today) && (form.kind == .adverb || group["year"] != nil || days.map(clock.isNearest) ?? false),
                    hasEnd: group["to"] != nil
                )
            }
        }
        return found.filter { time in
            !found.contains { $0.range != time.range && $0.range.lowerBound <= time.range.lowerBound && time.range.upperBound <= $0.range.upperBound }
        }
    }

    // MARK: - Words

    static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let names: Set = ["may", "april", "june", "august", "jan", "mar"]
    private static let numbers = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
    private static let ordinals = ["first", "second", "third", "fourth"]

    // `[0-9]`, because `\d` also finds the digits of other scripts, which `Int` cannot read.
    private static let weekday = "(?:\(weekdays.joined(separator: "|")))"
    private static let month = "(?:sept|\(months.map { "\($0.prefix(3))(?:\($0.dropFirst(3)))?" }.joined(separator: "|")))\\b\\.?"
    static let count = "(?:[1-9][0-9]{0,2}|an?|\(numbers.joined(separator: "|")))"
    private static let day = "(?:the )?[0-9]{1,2}(?:st|nd|rd|th)?"
    private static let date = "(?:\(day)[ -](?:of )?\(month)|\(month) \(day))"
    private static let year = "(?:(?:,? (?:of )?|-)(?<year>(?:19|20)[0-9]{2}|'[0-9]{2}|(?:last|this) year))?"

    private static func number(in text: String) -> Int? {
        text.firstMatch(of: /[0-9]+/).flatMap { Int($0.0) }
    }

    private static func month(in text: String) -> Int? {
        months.firstIndex { text.contains($0.prefix(3)) }.map { $0 + 1 }
    }

    // MARK: - Forms

    /// The named groups of a match, lowercased.
    private struct Groups {
        let text: String
        let match: NSTextCheckingResult

        subscript(name: String) -> String? {
            Range(match.range(withName: name), in: text).map { text[$0].lowercased() }
        }

        /// The number of a group, in digits or as a word: 1 for "a week", and
        /// for "the past week", which has no such group.
        func number(_ name: String) -> Int {
            guard let group = self[name] else { return 1 }
            return MeetingTime.number(in: group) ?? numbers.firstIndex(of: group).map { $0 + 1 } ?? 1
        }

        var unit: Calendar.Component {
            switch self["unit"] {
            case "week": .weekOfYear
            case "month": .month
            case "quarter": .quarter
            case "year": .year
            default: .day
            }
        }
    }

    private typealias Form = (kind: Kind, pattern: NSRegularExpression, days: (Groups, MeetingClock) -> Days?)

    private static func form(_ kind: Kind, _ pattern: String, _ days: @escaping (Groups, MeetingClock) -> Days?) -> Form {
        // Not in "v2.3 March", "$2025" or "2025/3".
        (kind, try! NSRegularExpression(pattern: "(?<![\\w$€£/.'-])\(pattern)(?![\\w/])", options: .caseInsensitive), days)
    }

    private static let forms: [Form] = {
        let to = "(?<to> (?:to|and|until|till|through) | ?[-–] ?)"
        return [
            // "20 December to 5 January", "between 8 and 12 December"
            form(.period, "(?<between>between )?(?<first>\(date)|\(day))\(to)(?<last>\(date)|\(day))\(year)", span(of:_:)),
            // "October to December", "October and November"
            form(.period, "(?<between>between )?(?<first>\(month))\(to)(?<last>\(month))\(year)", span(of:_:)),
            // "3 December", "Tuesday 13 January 2026", "3-Dec-2025"
            form(.day, "(?:(?<weekday>\(weekday)),? )?(?<date>\(date))\(year)") { group, clock in
                days(of: group, clock) { $0 ... $0 }
            },
            form(.period, "(?:the )?week (?<which>of|beginning|starting)(?: on)? (?:(?<weekday>\(weekday)),? )?(?<date>\(date))\(year)") { group, clock in
                days(of: group, clock) { group["which"] == "of" ? clock.back(0, .weekOfYear, from: $0) : $0 ... clock.adding(6, .day, to: $0) }
            },
            // "2026-01-14"
            form(.day, "(?<year>(?:19|20)[0-9]{2})-(?<month>[0-9]{2})-(?<day>[0-9]{2})") { group, clock in
                clock.day(group.number("year"), group.number("month"), group.number("day")).map { $0 ... $0 }
            },
            // "14/1", "14/01/2026", "14.01.2026"
            form(.day, "(?<first>[0-9]{1,2})/(?<second>[0-9]{1,2})(?:/(?<year>(?:20)?[0-9]{2}))?", dayInNumbers(of:_:)),
            form(.day, "(?<first>[0-9]{1,2})\\.(?<second>[0-9]{1,2})\\.(?<year>(?:20)?[0-9]{2})", dayInNumbers(of:_:)),
            // "Christmas Eve", "since the new year". "Over Christmas" has no clear days.
            form(.day, "(?<holiday>(?:christmas|new year'?s) (?:eve|day)|(?<=(?:since|before|after) )(?:christmas|(?:the )?new year(?:'?s)?))\(year)") { group, clock in
                let holiday = group["holiday"] ?? ""
                let (month, day) = holiday.contains("christmas") ? (12, holiday.hasSuffix("eve") ? 24 : 25) : holiday.hasSuffix("eve") ? (12, 31) : (1, 1)
                return clock.newest(group["year"]) { year in clock.day(year, month, day).map { $0 ... $0 } }
            },
            // "early March", "the first half of March", "the last two weeks of March".
            // "Before the end of March" ends with March, "since the end of March"
            // starts after it, and "since mid March" has no clear first day.
            form(.period, "(?:the )?(?:(?<part>early|(?<!before |after |since )mid|late|(?<!after |after the )(?:start|beginning)|(?<!before |before the |since |since the )end|(?:first|second) half)|(?<which>first|second|third|fourth|last) (?:(?<count>\(count)) )?(?<unit>day|week)s?)(?: (?:of|in))? (?<month>\(month))\(year)") { group, clock in
                let days: ClosedRange<Int>
                switch group["part"] {
                case "early", "start", "beginning": days = 1 ... 10
                case "mid": days = 11 ... 20
                case "late", "end": days = 21 ... 31
                case "first half": days = 1 ... 15
                case "second half": days = 16 ... 31
                default:
                    let size = group.number("count") * (group["unit"] == "week" ? 7 : 1)
                    guard let which = group["which"], let place = ordinals.firstIndex(of: which) else {
                        days = 1 - size ... 0
                        break
                    }
                    // "The second two weeks" is no time.
                    guard place == 0 || group["count"] == nil else { return nil }
                    days = place * size + 1 ... (place + 1) * size
                }
                return clock.newest(group["year"]) { clock.month($0, month(in: group["month"] ?? "") ?? 1, days) }
            },
            // "March", "March 2025"
            form(.period, "(?<month>\(month))\(year)") { group, clock in
                clock.newest(group["year"]) { clock.month($0, month(in: group["month"] ?? "") ?? 1) }
            },
            // "Q3", "H1 2026", "the first quarter of last year", "the second half of the year"
            form(.period, "(?:(?<code>q[1-4]|h[12])|(?:the )?(?<which>first|second|third|fourth) (?<size>quarter|half)(?: of the year)?)\(year)") { group, clock in
                let size = (group["code"] ?? group["size"])?.contains("q") == true ? 3 : 6
                let place = group["which"].flatMap(ordinals.firstIndex).map { $0 + 1 } ?? group.number("code")
                guard place * size <= 12 else { return nil }
                return clock.newest(group["year"]) { clock.month($0, (place - 1) * size + 1).lowerBound ... clock.month($0, place * size).upperBound }
            },
            form(.year, "(?<year>(?:19|20)[0-9]{2})") { group, clock in
                clock.month(group.number("year"), 1).lowerBound ... clock.month(group.number("year"), 12).upperBound
            },
            form(.adverb, "(?:the )?(?<which>last|previous|this) (?<unit>quarter|year)") { group, clock in
                clock.back(group["which"] == "this" ? 0 : 1, group.unit)
            },
            // "3 weeks ago", "two months back"
            form(.adverb, "(?<count>\(count)) (?<unit>day|week|month|year)s? (?:ago|back)") { group, clock in
                clock.back(group.number("count"), group.unit)
            },
            form(.adverb, "the (?:day before yesterday|(?<unit>week|month|year) before last)") { group, clock in
                clock.back(2, group.unit)
            },
            // "the last 30 days", "the past quarter"
            form(.adverb, "(?:the )?(?:last|past) (?<count>\(count)) (?<unit>day|week|month|quarter|year)s?") { group, clock in
                clock.past(group.number("count"), group.unit)
            },
            form(.adverb, "(?:the )?past (?<unit>week|month|quarter|year)") { group, clock in
                clock.past(1, group.unit)
            },
            form(.weekday, "(?:last )?(?<weekday>\(weekday))") { group, clock in
                clock.last(group["weekday"], before: 1).map { $0 ... $0 }
            },
            // On a Sunday, "last weekend" is not this one.
            form(.weekday, "(?:(?:at|on|over) )?(?:(?<which>the|last) )?weekend") { group, clock in
                clock.last("saturday", before: group["which"] == "last" ? 2 : 0).map { $0 ... clock.adding(1, .day, to: $0) }
            },
        ]
    }()

    /// In the order of the user's region, or in the only one that gives a day.
    private static func dayInNumbers(of group: Groups, _ clock: MeetingClock) -> Days? {
        let (first, second) = (group.number("first"), group.number("second"))
        return clock.newest(group["year"]) { year in
            let orders = [clock.day(year, second, first), clock.day(year, first, second)]
            return (clock.isDayFirst ? orders : orders.reversed()).compactMap { $0 }.first.map { $0 ... $0 }
        }
    }

    private static func span(of group: Groups, _ clock: MeetingClock) -> Days? {
        guard let first = group["first"], let last = group["last"], first != last,
              let firstMonth = month(in: first) ?? month(in: last), let lastMonth = month(in: last) ?? month(in: first) else { return nil }
        let (firstDay, lastDay) = (number(in: first), number(in: last))
        // "March and June" are two times.
        guard group["between"] != nil || group["to"] != " and " || firstDay == nil && lastMonth == firstMonth % 12 + 1 else { return nil }
        let isOverNewYear = (lastMonth, lastDay ?? 31) < (firstMonth, firstDay ?? 1)
        guard !isOverNewYear || firstMonth != lastMonth else { return nil }
        return clock.newest(group["year"], isOver: true) { year in
            guard let start = clock.day(isOverNewYear ? year - 1 : year, firstMonth, firstDay ?? 1),
                  let end = lastDay.map({ clock.day(year, lastMonth, $0) }) ?? clock.month(year, lastMonth).upperBound else { return nil }
            return start ... end
        }
    }

    /// The days that `span` gives for a date: "the week of 1 December" can have
    /// begun before the date. Nil when the weekday of "Tuesday 13 January" is
    /// another one.
    private static func days(of group: Groups, _ clock: MeetingClock, span: (Date) -> Days) -> Days? {
        guard let date = group["date"], let month = month(in: date), let number = number(in: date) else { return nil }
        var day: Date?
        let days = clock.newest(group["year"]) { year in
            day = clock.day(year, month, number)
            return day.map(span)
        }
        guard let weekday = group["weekday"], let day else { return days }
        return clock.weekday(of: day) == weekday ? days : nil
    }
}

// MARK: - Day words of a meeting

extension MeetingTime {
    /// `text` of a meeting, with the date in place of each word that names a
    /// day from the day of the meeting: "tomorrow" is "Wed 24 Dec", "tonight"
    /// is "Tue 23 Dec in the evening". The model takes such a word as from
    /// `now`. The text of a meeting of today stays, and so does that of a
    /// meeting that goes on past midnight, which has two such days. A weekday
    /// and a week stay: "Monday" in a summary can be the Monday before the
    /// meeting. English only.
    static func dated(_ text: String, startedAt: Date, endedAt: Date?, now: Date, calendar: Calendar) -> String {
        guard !calendar.isDate(startedAt, inSameDayAs: now), calendar.isDate(startedAt, inSameDayAs: endedAt ?? startedAt) else { return text }
        let matches = dayWords.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return text }
        let clock = MeetingClock(now: startedAt, calendar: calendar)
        let formatter = formatter(calendar: clock.calendar)
        var text = text
        for match in matches.reversed() {
            guard let range = Range(match.range, in: text), isDayWord(at: range, in: text) else { continue }
            let group = Groups(text: text, match: match)
            let date = clock.adding(group["tomorrow"] != nil ? 1 : group["yesterday"] != nil ? -1 : 0, .day, to: clock.today)
            // "Thu 25 Dec" names the nearest 25 Dec, which is one of another
            // year from half a year on.
            let year = abs(clock.calendar.dateComponents([.day], from: date, to: now).day ?? 0) < 183 ? "" : " yyyy"
            let word = text[range].lowercased()
            let part = if word == "tonight" {
                " in the evening"
            } else if let part = ["morning", "afternoon", "evening"].first(where: word.hasSuffix) {
                " in the \(part)"
            } else {
                word.hasSuffix("night") ? " at night" : ""
            }
            formatter.dateFormat = "EEE d MMM" + year
            text.replaceSubrange(range, with: formatter.string(from: date) + part)
        }
        return text
    }

    private static let dayWords = try! NSRegularExpression(
        pattern: "(?<![\\w'’-])(?:today|tonight|this\\h+(?:morning|afternoon|evening)|(?<tomorrow>tomorrow)|(?<yesterday>yesterday))(?:\\h+(?:morning|afternoon|evening|night))?+(?![\\w'’-])",
        options: .caseInsensitive
    )

    /// Not in a line with a quote, which can tell what was said on another
    /// day; not in code marks; not in "the day after tomorrow" or "the day
    /// before yesterday"; not in a link, an email address or a name with a
    /// dot: "today.com"; and not "Today" in the middle of a sentence, which is
    /// a name: "the Today show".
    private static func isDayWord(at range: Range<String.Index>, in text: String) -> Bool {
        let before = text[..<range.lowerBound]
        let line = before[(before.lastIndex(of: "\n").map(before.index(after:)) ?? before.startIndex)...]
        let after = text[range.upperBound...].prefix { $0 != "\n" }
        guard !(line + after).contains(where: { "\"“”‘".contains($0) }), before.firstMatch(of: /(?i)\bday[\s*_]+(?:after|before)[\s*_]*$/) == nil else { return false }
        guard line.count(where: { $0 == "`" }).isMultiple(of: 2) else { return false }
        let token = String(line.reversed().prefix { !$0.isWhitespace }.reversed()) + text[range] + after.prefix { !$0.isWhitespace }
        guard !token.contains(where: { "/@=".contains($0) }), !token.trimmingCharacters(in: .punctuationCharacters).contains(".") else { return false }
        return (text[range].first?.isLowercase ?? false) || line.firstMatch(of: /(?:^|[.!?:*•\]-])\s*$/) != nil
    }

    static func format(_ date: Date, _ pattern: String, calendar: Calendar) -> String {
        let formatter = formatter(calendar: calendar)
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    private static func formatter(calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        return formatter
    }

    /// `text` with the short month and weekday of a date in full, "Fri 8 Jan"
    /// and "Sat, Jan 9" as "Friday 8 January" and "Saturday, January 9", and
    /// each number of one or two digits with no ending, "8th" as "8", so that
    /// an answer check finds the date of a sentence in a source that writes
    /// it the other way.
    /// Not short the other way round: the tagger takes "Sat" for "sit". Not
    /// for the search index, whose rows keep the words of the line.
    static func writtenOut(_ text: String) -> String {
        guard text.contains(where: \.isNumber) else { return text }
        return text
            .replacing(dayNumber) { $0.output.1 }
            .replacing(dayMonth) { "\($0.output.1) \(fullName($0.output.2))" }
            .replacing(monthDay) { "\(fullName($0.output.1)) \($0.output.2)" }
            .replacing(shortWeekday) { fullName($0.output.1) }
    }

    /// `text` without its dates, for a test of the names in it: the month of
    /// "Apr 8" or "Wed 13 Jan" is no person April or Jan.
    static func withoutDates(_ text: String) -> String {
        guard text.contains(where: \.isNumber) else { return text }
        return writtenOut(text).replacing(fullDate, with: "")
    }

    private static func fullName(_ short: Substring) -> String {
        fullNames[String(short), default: String(short)]
    }

    private static let dayNumber = /\b([0-9]{1,2})(?:st|nd|rd|th)\b/
    private static let dayMonth = /\b([0-9]{1,2}) (Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\b/
    private static let monthDay = /\b(Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Oct|Nov|Dec) ([0-9]{1,2})\b/
    private static let shortWeekday = /\b(Mon|Tue|Wed|Thu|Fri|Sat|Sun)(?=,? (?:[0-9]{1,2} (?:January|February|March|April|May|June|July|August|September|October|November|December)\b|(?:January|February|March|April|May|June|July|August|September|October|November|December) [0-9]))/
    private static let fullDate = /\b(?:(?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday),? )?(?:[0-9]{1,2} (?:January|February|March|April|May|June|July|August|September|October|November|December)|(?:January|February|March|April|May|June|July|August|September|October|November|December) [0-9]{1,2})\b/
    private static let fullNames: [String: String] = {
        let names = formatter(calendar: Calendar(identifier: .gregorian))
        return Dictionary(uniqueKeysWithValues: zip(names.shortWeekdaySymbols + names.shortMonthSymbols, names.weekdaySymbols + names.monthSymbols))
    }()
}

/// The days of the Gregorian calendar, seen from today, with the week of the
/// user.
private struct MeetingClock {
    let today: Date
    /// "5/6" is 5 June where the user lives, not 6 May.
    let isDayFirst: Bool
    let calendar: Calendar

    init(now: Date, calendar: Calendar) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        gregorian.firstWeekday = calendar.firstWeekday
        self.calendar = gregorian
        today = gregorian.startOfDay(for: now)
        let order = DateFormatter.dateFormat(fromTemplate: "dM", options: 0, locale: calendar.locale ?? .current) ?? ""
        isDayFirst = order.firstIndex(of: "d").map { order[$0...].contains("M") } ?? false
    }

    func weekday(of date: Date) -> String {
        MeetingTime.weekdays[calendar.component(.weekday, from: date) - 1]
    }

    /// The newest such weekday that is at least `count` days before today.
    func last(_ weekday: String?, before count: Int) -> Date? {
        (count ..< count + 7).map { adding(-$0, .day, to: today) }.first { self.weekday(of: $0) == weekday }
    }

    /// Nil for 31 April.
    func day(_ year: Int, _ month: Int, _ day: Int) -> Date? {
        let parts = DateComponents(year: year, month: month, day: day)
        return parts.isValidDate(in: calendar) ? calendar.date(from: parts) : nil
    }

    /// The days of a month, or some of them: 0 is the last day, -1 the one
    /// before it.
    func month(_ year: Int, _ month: Int, _ days: ClosedRange<Int> = 1 ... 31) -> MeetingTime.Days {
        let first = calendar.date(from: DateComponents(year: year, month: month)) ?? today
        let count = calendar.range(of: .day, in: .month, for: first)?.count ?? 28
        let place = { (day: Int) in min(max(day < 1 ? count + day : day, 1), count) }
        return adding(place(days.lowerBound) - 1, .day, to: first) ... adding(place(days.upperBound) - 1, .day, to: first)
    }

    /// `days` of the year that the words name, or of the newest year in which
    /// they have begun. With `isOver`, nil when they are not over: in February,
    /// "January to March" can mean this year or the last one.
    func newest(_ year: String?, isOver: Bool = false, _ days: (Int) -> MeetingTime.Days?) -> MeetingTime.Days? {
        let this = calendar.component(.year, from: today)
        guard let year else {
            // "20 December to 5 January" ends in the next year, and 29
            // February can be 8 years away.
            for number in stride(from: this + 1, through: this - 8, by: -1) {
                if let found = days(number), found.lowerBound <= today { return isOver && found.upperBound > today ? nil : found }
            }
            return nil
        }
        guard let number = Int(year.filter(\.isNumber)) else { return days(year.hasPrefix("this") ? this : this - 1) }
        return days(number < 100 ? 2000 + number : number)
    }

    /// The day, week, month, quarter or year that is `count` of them before
    /// the one of `date`.
    func back(_ count: Int, _ unit: Calendar.Component, from date: Date? = nil) -> MeetingTime.Days {
        let then = before(date ?? today, count, unit)
        if unit == .quarter {
            let (year, month) = (calendar.component(.year, from: then), (calendar.component(.month, from: then) - 1) / 3 * 3 + 1)
            return self.month(year, month).lowerBound ... self.month(year, month + 2).upperBound
        }
        guard let interval = calendar.dateInterval(of: unit, for: then) else { return then ... then }
        return interval.start ... adding(-1, .day, to: interval.end)
    }

    /// The last `count` days, weeks, months, quarters or years, which end
    /// today: on 2 February, the past month starts on 3 January.
    func past(_ count: Int, _ unit: Calendar.Component) -> MeetingTime.Days {
        adding(1, .day, to: before(today, count, unit)) ... today
    }

    func isNearest(_ days: MeetingTime.Days) -> Bool {
        today.timeIntervalSince(days.upperBound) <= adding(1, .year, to: days.lowerBound).timeIntervalSince(today)
    }

    /// The first moment of the day: the clocks can change at midnight.
    func adding(_ count: Int, _ unit: Calendar.Component, to date: Date) -> Date {
        calendar.date(byAdding: unit, value: count, to: date).map(calendar.startOfDay) ?? date
    }

    /// A calendar cannot add quarters.
    private func before(_ date: Date, _ count: Int, _ unit: Calendar.Component) -> Date {
        unit == .quarter ? adding(-3 * count, .month, to: date) : adding(-count, unit, to: date)
    }
}
