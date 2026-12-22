import Foundation

/// What the Meetings page lists.
enum MeetingListScope: Hashable {
    case all
    case openActionItems
    case trash
    /// The People page, on its People or Companies list.
    case people(MeetingPeopleTab)
    /// The page of a person, by `MeetingPerson.key`.
    case person(String)
    /// The page of a company, by its email domain.
    case company(String)
    case folder(UUID)

    /// The meetings that an Ask of this list reads; nil when the list has
    /// no Ask.
    var askScope: MeetingLibraryScope? {
        switch self {
        case .all: .all
        case let .person(key): .person(key)
        case let .company(domain): .company(domain)
        case let .folder(id): .folder(id)
        case .openActionItems, .trash, .people: nil
        }
    }
}

enum MeetingPeopleTab: Hashable {
    case people
    case companies
}

/// A meeting's day in a short label: "Today", "Yesterday" or "17 Nov".
enum MeetingDayText {
    static func text(_ date: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) {
            return "Today"
        }
        if calendar.isDateInYesterday(date) {
            return "Yesterday"
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// "Tue, 17 Nov"
    static func withWeekday(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}

/// One action item of one meeting, as a row of a list.
struct MeetingActionItemRow: Identifiable, Equatable {
    let meetingID: UUID
    let item: MeetingActionItem

    var id: String {
        "\(meetingID.uuidString)/\(item.key)"
    }
}

/// The action items of one meeting's saved summary, for Open action items.
struct MeetingActionItemGroup: Equatable {
    let meetingID: UUID
    /// One per key, in the order of the summary.
    let items: [MeetingActionItem]

    var rows: [MeetingActionItemRow] {
        items.map { MeetingActionItemRow(meetingID: meetingID, item: $0) }
    }
}

/// What the meetings list shows and searches for one meeting.
struct MeetingListText: Equatable, Sendable {
    /// The summary as plain text, without its headings: they are the
    /// template's section names.
    let summaryLines: [String]
    /// The notes as plain text, with their headings.
    let noteLines: [String]
    /// The transcript's segment texts, in time order.
    let transcript: [String]
    /// The UTF-8 of every line, folded once: a search compares only bytes.
    /// 0xFF, which UTF-8 never has, ends each line.
    private let folded: Data

    init(summary: String?, notes: String, transcript: [String]) {
        summaryLines = summary.map { MarkdownPlainText.lines(of: $0, headings: false) } ?? []
        noteLines = MarkdownPlainText.lines(of: notes, headings: true)
        self.transcript = transcript
        folded = (summaryLines + noteLines + transcript).reduce(into: Data()) { folded, line in
            folded.append(contentsOf: Self.folded(line).utf8)
            folded.append(0xFF)
        }
    }

    /// The line under the meeting's title.
    func snippet(for status: MeetingStatus) -> String? {
        switch status {
        case .summaryFailed:
            return MeetingStatus.summaryFailedTitle + "."
        case .noSpeech:
            return MeetingStatus.noSpeechTitle + "."
        case .done:
            return summaryLines.first.map(Self.firstSentence)
        case .notTranscribed:
            return transcript.first ?? "No transcript yet."
        case .planned:
            return noteLines.first ?? "Not recorded."
        case .recording, .paused, .finishing, .summarizing, .interrupted:
            return transcript.first
        }
    }

    /// The first summary, notes or transcript line that contains `query`.
    func line(matching query: String) -> String? {
        guard let match = folded.range(of: Data(Self.folded(query).utf8)) else { return nil }
        let index = folded[..<match.lowerBound].count { $0 == 0xFF }
        return (summaryLines + noteLines + transcript)[index]
    }

    /// `text` without case, accents and marks, so that bytes compare as
    /// `range(of:options:)` compares. `folding` alone keeps the marks of Hindi
    /// ("हूँ" and "हूं") and the non-joiner of Persian.
    private static func folded(_ text: String) -> String {
        let folded = text.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard !folded.utf8.allSatisfy({ $0 < 0x80 }) else { return folded }
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter { !$0.properties.isGraphemeExtend }))
    }

    private static func firstSentence(of text: String) -> String {
        var sentence = text
        text.enumerateSubstrings(in: text.startIndex ..< text.endIndex, options: .bySentences) { substring, _, _, stop in
            if let substring {
                sentence = substring.trimmingCharacters(in: .whitespaces)
            }
            stop = true
        }
        return sentence
    }
}

/// The meetings that a search of the list finds.
struct MeetingListMatches: Equatable {
    var ids: Set<UUID> = []
    /// The first line that holds the query, of each meeting whose text has
    /// one. A meeting without one matches by its title.
    var lines: [UUID: String] = [:]
}

enum MeetingDurationText {
    /// "1 min" at least, "38 min", "1 h 52 min", "2 h".
    static func text(_ seconds: TimeInterval) -> String {
        let minutes = minutes(seconds)
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 {
            return "\(minutes) min"
        }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// Whole minutes, at least 1.
    static func minutes(_ seconds: TimeInterval) -> Int {
        max(1, Int((seconds / 60).rounded()))
    }

    /// "4 hours", "15 minutes", "1 hour, 30 minutes", in English like the
    /// rest of the app's copy.
    static func spelledOut(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.hour, .minute]
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        formatter.calendar = calendar
        return formatter.string(from: seconds) ?? text(seconds)
    }

    /// "42 minutes of audio from 10:02 AM are saved.": the recorded time,
    /// without the pauses, of a meeting that has no transcript yet.
    /// After a continuation that started new files, the files hold only the
    /// audio from `audioStart`.
    static func savedAudio(of record: MeetingRecord) -> String {
        let timeline = MeetingTimeline(pauses: record.pauses)
        let audioStart = Double(record.audioStart) / Double(MeetingAudioFormat.sampleRate)
        let recorded = record.duration.map { timeline.audioSeconds(forWallSeconds: $0) - audioStart } ?? 0
        let minutes = max(1, Int((recorded / 60).rounded()))
        let time = record.startedAt.addingTimeInterval(timeline.wallSeconds(forSample: record.audioStart)).formatted(date: .omitted, time: .shortened)
        return "\(spelledOut(TimeInterval(minutes * 60))) of audio from \(time) \(minutes == 1 ? "is" : "are") saved."
    }
}
