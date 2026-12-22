import Foundation
import NaturalLanguage
import SuniyeControl
import UniformTypeIdentifiers

/// Reads a transcript file into the lines of a meeting: WebVTT, SubRip,
/// Otter text, and timed text in a text or Markdown file.
enum MeetingTranscriptFile {
    struct Source: Sendable {
        let segments: [MeetingSegment]
        /// A line of the file names its speaker.
        let namedSpeakers: Bool
        let enoughSpeech: Bool
        /// The latest line end.
        let seconds: TimeInterval
        let title: String
        let startedAt: Date?
    }

    static let extensions: Set<String> = ["vtt", "srt", "txt", "md", "markdown"]

    /// Also every other text type: the file panel offers them, because they
    /// conform to the type of `txt`. They are read as a TXT file.
    static func reads(_ url: URL) -> Bool {
        let fileExtension = url.pathExtension.lowercased()
        return extensions.contains(fileExtension) || UTType(filenameExtension: fileExtension)?.conforms(to: .plainText) == true
    }

    /// A transcript of 4 hours is 1 to 2 MB.
    private static let largestFile = 32 * 1024 * 1024

    /// Refuses a file larger than 32 MB, one with no timed line, and one
    /// whose latest line ends after `limit`. A cancel of the task stops it
    /// with `CancellationError`.
    @concurrent static func read(_ url: URL, limit: TimeInterval) async throws -> Source {
        let file = url.resolvingSymlinksInPath()
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= largestFile,
              let text = decode(try Data(contentsOf: file)) else { throw MeetingImportError.noTranscript }
        let rows = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let parsed: [Line]
        switch url.pathExtension.lowercased() {
        case "vtt":
            parsed = try webVTT(rows)
        case "srt":
            parsed = try subRip(rows)
        case "md", "markdown":
            parsed = try timedText(rows, markdown: true)
        default:
            let timed = try timedText(rows, markdown: false)
            parsed = timed.contains { !$0.text.isEmpty } ? timed : try otterText(rows)
        }
        let spoken = parsed.filter { !$0.text.isEmpty }.sorted { $0.start < $1.start }
        guard let lastStart = spoken.last?.start else { throw MeetingImportError.noTranscript }
        let limitMilliseconds = Int(limit * 1000)
        guard lastStart <= limitMilliseconds else { throw MeetingImportError.tooLong }
        let lines = try withEnds(spoken)
        let lastEnd = lines.map(\.end).max() ?? lastStart
        guard lastEnd <= limitMilliseconds else { throw MeetingImportError.tooLong }
        let samplesPerMillisecond = MeetingAudioFormat.sampleRate / 1000
        var segments: [MeetingSegment] = []
        for line in lines {
            try Task.checkCancellation()
            for piece in pieces(of: line.text) {
                segments.append(MeetingSegment(
                    id: UUID(),
                    track: .them,
                    audioStart: line.start * samplesPerMillisecond,
                    audioEnd: line.end * samplesPerMillisecond,
                    text: piece,
                    speaker: line.speaker
                ))
            }
        }
        return Source(
            segments: segments,
            namedSpeakers: segments.contains { $0.speaker != nil },
            enoughSpeech: MeetingSummaryWriter.hasEnoughSpeech(segments, notes: ""),
            seconds: Double(lastEnd) / 1000,
            title: title(of: url),
            startedAt: MeetingImport.startDate(of: file)
        )
    }

    // MARK: - Lines

    /// A line as the file gives it. Times in milliseconds from the start of
    /// the file's meeting.
    private struct Line {
        let start: Int
        let end: Int?
        let speaker: String?
        var text: String
        /// The "Name: " that `text` started with in the file; nil when
        /// something else names the speaker, or nothing does.
        var nameStart: String?
    }

    private struct TimedLine {
        let start: Int
        let end: Int
        let speaker: String?
        let text: String
    }

    private static let defaultLength = 2_000
    private static let wordsPerLine = 60

    /// `sorted` by start. A missing end, or one that is not after its start,
    /// becomes the next later start, else the start and 2 s.
    private static func withEnds(_ sorted: [Line]) throws -> [TimedLine] {
        var lines: [TimedLine] = []
        var nextStart: Int?
        var following: Int?
        for line in sorted.reversed() {
            try Task.checkCancellation()
            if let following, following > line.start {
                nextStart = following
            }
            let given = line.end.flatMap { $0 > line.start ? $0 : nil }
            lines.append(TimedLine(start: line.start, end: given ?? nextStart ?? line.start + defaultLength, speaker: line.speaker, text: line.text))
            following = line.start
        }
        return lines.reversed()
    }

    /// A line of more than `wordsPerLine` words as pieces of at most that
    /// many: whole sentences first, and a sentence that is longer is cut
    /// before a word. Words are counted as `MeetingTranscript.wordCount`
    /// counts them.
    private static func pieces(of text: String) -> [String] {
        let words = tokens(.word, of: text)
        guard words.count > wordsPerLine else { return [text] }
        let sentenceEnds = tokens(.sentence, of: text).map(\.upperBound)
        var sentences: [[Range<String.Index>]] = [[]]
        var sentence = 0
        for word in words {
            while sentence < sentenceEnds.count - 1, word.lowerBound >= sentenceEnds[sentence] {
                sentence += 1
                sentences.append([])
            }
            sentences[sentences.count - 1].append(word)
        }
        var cuts: [String.Index] = []
        var count = 0
        for words in sentences where !words.isEmpty {
            if count + words.count <= wordsPerLine {
                count += words.count
                continue
            }
            if count > 0 {
                cuts.append(words[0].lowerBound)
            }
            count = words.count
            var first = 0
            while count > wordsPerLine {
                first += wordsPerLine
                cuts.append(words[first].lowerBound)
                count -= wordsPerLine
            }
        }
        let bounds = [text.startIndex] + cuts + [text.endIndex]
        return zip(bounds, bounds.dropFirst()).map { text[$0 ..< $1].trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func tokens(_ unit: NLTokenUnit, of text: String) -> [Range<String.Index>] {
        let tokenizer = NLTokenizer(unit: unit)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex ..< text.endIndex)
    }

    // MARK: - Cue blocks (WebVTT and SubRip)

    /// Blocks between blank rows whose first or second row is a
    /// `start --> end` row; the rows after it are the cue text, joined with
    /// spaces. `NOTE`, `STYLE` and `REGION` blocks are not cues.
    private static func cues(_ rows: [Substring], _ line: (_ start: Int, _ end: Int?, _ text: String) -> Line) throws -> [Line] {
        var lines: [Line] = []
        var block: [Substring] = []
        func endBlock() {
            defer { block = [] }
            guard let first = block.first?.split(whereSeparator: \.isWhitespace).first, !["NOTE", "STYLE", "REGION"].contains(first),
                  let timeRow = block.prefix(2).firstIndex(where: { $0.contains("-->") }) else { return }
            let times = block[timeRow].components(separatedBy: "-->")
            guard times.count == 2, let start = milliseconds(times[0]) else { return }
            let end = times[1].split(whereSeparator: \.isWhitespace).first.flatMap { milliseconds(String($0)) }
            let text = block[(timeRow + 1)...].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
            lines.append(line(start, end, text))
        }
        for row in rows {
            try Task.checkCancellation()
            if row.trimmingCharacters(in: .whitespaces).isEmpty {
                endBlock()
            } else {
                block.append(row)
            }
        }
        endBlock()
        return lines
    }

    /// The speaker is the first `<v Name>` of a cue, else a "Name: " prefix.
    private static func webVTT(_ rows: [Substring]) throws -> [Line] {
        let voiceTag = /<v(?:\.[^\s>]*)?\s+([^>]+)>/
        return withoutFalseNames(try cues(rows) { start, end, cue in
            let text = plain(cue)
            if let voice = cue.firstMatch(of: voiceTag).flatMap({ speakerName($0.output.1) }) {
                return Line(start: start, end: end, speaker: voice, text: text)
            }
            return cueLine(start, end, text)
        })
    }

    /// A "Name: " prefix names the speaker of its cue and of the cues after
    /// it up to the next prefix: Otter writes the name on the first cue of a
    /// turn only.
    private static func subRip(_ rows: [Substring]) throws -> [Line] {
        var speaker: String?
        return withoutFalseNames(try cues(rows) { cueLine($0, $1, plain($2)) }).map { line in
            speaker = line.speaker ?? speaker
            return Line(start: line.start, end: line.end, speaker: speaker, text: line.text)
        }
    }

    private static func cueLine(_ start: Int, _ end: Int?, _ text: String) -> Line {
        guard let prefix = speakerPrefix(text) else { return Line(start: start, end: end, speaker: nil, text: text) }
        return Line(start: start, end: end, speaker: prefix.speaker, text: prefix.text, nameStart: String(text.dropLast(prefix.text.count)))
    }

    /// A file names its speakers when its first line starts with a "Name: ",
    /// or when two lines and one line in ten have a speaker. In any other
    /// file, a start such as "And a last question: " belongs to the sentence.
    private static func withoutFalseNames(_ lines: [Line]) -> [Line] {
        let named = lines.count { $0.speaker != nil }
        guard lines.first?.nameStart == nil, named < 2 || named * 10 < lines.count else { return lines }
        return lines.map { line in
            line.nameStart.map { Line(start: line.start, end: line.end, speaker: nil, text: $0 + line.text) } ?? line
        }
    }

    /// "Name: text" with a name of 1 to 4 words, at most 40 characters, and
    /// no "?". A word may end in "." only as an initial ("S.") or a title
    /// ("Dr."), and a "." inside a word is allowed ("priya.shah"), so
    /// "Yes. The plan: ship" is no name.
    private static func speakerPrefix(_ text: String) -> (speaker: String, text: String)? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let rest = text[text.index(after: colon)...]
        guard rest.first?.isWhitespace == true, let speaker = speakerName(text[..<colon]), speaker.count <= 40,
              !speaker.contains("?") else { return nil }
        let words = speaker.split(separator: " ")
        guard words.count <= 4, words.allSatisfy({ !$0.hasSuffix(".") || isInitialOrTitle($0.dropLast()) }) else { return nil }
        return (speaker, rest.trimmingCharacters(in: .whitespaces))
    }

    private static let titles: Set<String> = ["dr", "mr", "mrs", "ms", "mx", "prof", "jr", "sr"]

    /// "S", "J.R" or a title such as "Dr".
    private static func isInitialOrTitle(_ word: Substring) -> Bool {
        word.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { $0.count == 1 && $0.first?.isLetter == true }
            || titles.contains(word.lowercased())
    }

    /// The cue text without its tags and entities. A tag starts with a
    /// letter or a digit, so "x < 5 and y > 2" stays.
    private static func plain(_ text: String) -> String {
        text.replacing(/<\/?(?:[A-Za-z][^<>\s]*(?:\s[^<>]*)?|\d[\d:.]*)>/, with: "")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Otter text

    /// "Name  0:16" rows, each followed by its text rows up to a blank row
    /// or the next header.
    private static func otterText(_ rows: [Substring]) throws -> [Line] {
        let header = /^([^\s\[\]:][^\[\]:]*?)\s{2,}(\d{1,2}:\d{2}(?::\d{2})?)\s*$/
        var lines: [Line] = []
        var inTurn = false
        for row in rows {
            try Task.checkCancellation()
            let trimmed = row.trimmingCharacters(in: .whitespaces)
            if let match = row.wholeMatch(of: header), let start = milliseconds(String(match.output.2)) {
                lines.append(Line(start: start, end: nil, speaker: speakerName(match.output.1), text: ""))
                inTurn = true
            } else if trimmed.isEmpty {
                inTurn = false
            } else if inTurn, !trimmed.lowercased().hasPrefix("transcribed by https://otter.ai") {
                lines[lines.count - 1].text += (lines[lines.count - 1].text.isEmpty ? "" : " ") + trimmed
            }
        }
        return lines
    }

    // MARK: - Timed text

    /// "[mm:ss] Name: text", "Name [mm:ss]: text" and "[mm:ss] text" rows;
    /// a leading time comes first. A row with no time joins the line before
    /// it; rows before the first timed row are dropped. In Markdown, heading
    /// and list marks go first, then the bold and italic marks of the time
    /// and the name; a heading, a code fence or a rule with no time joins
    /// nothing.
    private static func timedText(_ rows: [Substring], markdown: Bool) throws -> [Line] {
        let timeThenName = /^\[([0-9:.,]+)\]\s*([^:\[\]]{1,60}?)\s*:\s+(.*)$/
        let nameThenTime = /^([^\[\]]{1,60}?)\s*\[([0-9:.,]+)\]\s*:\s*(.*)$/
        let timeOnly = /^\[([0-9:.,]+)\]\s*(.*)$/
        let headingMark = /^#{1,6}(?:\s+|$)/
        let listMark = /^(?:[-*+]|\d+[.)])\s+/
        let fenceOrRule = /^(?:```|~~~).*|^(?:-{3,}|\*{3,}|_{3,})$/
        func timedLine(_ text: String) -> Line? {
            if let match = text.wholeMatch(of: timeThenName), let start = milliseconds(String(match.output.1)) {
                return Line(start: start, end: nil, speaker: speakerName(match.output.2), text: String(match.output.3), nameStart: String(text[match.output.2.startIndex ..< match.output.3.startIndex]))
            }
            if let match = text.wholeMatch(of: nameThenTime), let start = milliseconds(String(match.output.2)) {
                return Line(start: start, end: nil, speaker: speakerName(match.output.1), text: String(match.output.3))
            }
            if let match = text.wholeMatch(of: timeOnly), let start = milliseconds(String(match.output.1)) {
                return Line(start: start, end: nil, speaker: nil, text: String(match.output.2))
            }
            return nil
        }
        var lines: [Line] = []
        for row in rows {
            try Task.checkCancellation()
            var text = row.trimmingCharacters(in: .whitespaces)
            var joins = true
            if markdown {
                joins = text.firstMatch(of: headingMark) == nil && text.wholeMatch(of: fenceOrRule) == nil
                text = text.replacing(headingMark, with: "").replacing(listMark, with: "")
            }
            if let line = timedLine(markdown ? withoutEmphasisMarks(text) : text) {
                lines.append(line)
            } else if !text.isEmpty, joins, !lines.isEmpty {
                lines[lines.count - 1].text += (lines[lines.count - 1].text.isEmpty ? "" : " ") + text
            }
        }
        return withoutFalseNames(lines)
    }

    /// A Markdown row without the `*` and `_` marks of its time and name:
    /// the text up to the first ":" after the time, or up to the time when
    /// no ":" follows it. The rest keeps its marks, except those that close
    /// the name.
    private static func withoutEmphasisMarks(_ row: String) -> String {
        guard let time = row.firstIndex(of: "]") else { return row }
        let end = row[time...].firstIndex(of: ":").map { row.index(after: $0) } ?? row.index(after: time)
        let marks: Set<Character> = ["*", "_"]
        let rest = row[end...]
        return String(row[..<end].filter { !marks.contains($0) }) + rest.drop { marks.contains($0) }
    }

    // MARK: - Text

    /// The name with each run of spaces and tabs as one space; nil when
    /// empty. The transcript tab keeps a tab between a line's speaker and
    /// its text.
    private static func speakerName(_ name: some StringProtocol) -> String? {
        let words = name.split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// "00:01:02,500", "01:02.500" or "1:02" as milliseconds.
    private static func milliseconds(_ text: String) -> Int? {
        TranscriptClock.milliseconds(from: text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    /// UTF-8 without or with a byte order mark, or UTF-16 with one.
    private static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: data.dropFirst(3), encoding: .utf8)
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        return String(data: data, encoding: .utf8)
    }

    /// The file name without its extension and without Otter's "_otter_ai".
    private static func title(of url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        for suffix in ["_otter_ai", "_otter.ai"] where name.lowercased().hasSuffix(suffix) && name.count > suffix.count {
            return String(name.dropLast(suffix.count))
        }
        return name
    }
}
