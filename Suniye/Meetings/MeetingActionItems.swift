import Foundation

/// One GFM task line of a summary: `- [ ] text` (open) or `- [x] text`.
struct MeetingActionItem: Equatable, Sendable {
    let text: String
    let isDone: Bool
    /// Lines with one key are one item: a check sets all of them.
    let key: String
}

/// One list item of a summary section, such as an action item or a
/// decision. A plain list item is not done.
struct MeetingSectionItem: Equatable, Sendable {
    let text: String
    let isDone: Bool

    /// The item in a list that the app writes: a checked task ends with
    /// "(done)".
    var listedText: String {
        isDone ? MeetingActionItems.saidDone(text) : text
    }
}

/// The action items and the open questions of one meeting's saved
/// summary.
struct MeetingFollowUpItems: Equatable {
    /// One per key, in the order of the summary.
    let items: [MeetingActionItem]
    /// The items of its "Open questions" sections that are not done.
    let questions: [String]
    /// False when the meeting has no saved summary, or one with no text.
    let isSaved: Bool

    init(summary: String?) {
        items = MeetingActionItems.uniqueItems(in: summary ?? "")
        questions = MeetingActionItems.sectionItems(named: ["open questions"], in: summary ?? "").filter { !$0.isDone }.map(\.text)
        isSaved = summary?.contains(where: { !$0.isWhitespace }) == true
    }

    /// Changes with the text or the check of an action item.
    var digest: String {
        MeetingTextDigest.text(items.map { "\($0.isDone ? "x" : " ")\t\($0.text)" }.joined(separator: "\n"))
    }
}

/// A list of the action items of a saved summary, as an Ask of the meeting
/// gives it, and the `MeetingFollowUpItems.digest` of that summary.
struct MeetingSummaryAnswer: Sendable {
    let answer: MeetingAnswer
    let digest: String
}

/// What the Last time card of an event page shows: the open action items
/// and open questions of one done meeting, and the rows that the user
/// checked on the page. Nil when nothing is open.
struct MeetingLastTime {
    let record: MeetingRecord
    let rows: [MeetingActionItemRow]
    let questions: [String]

    init?(record: MeetingRecord, items: MeetingFollowUpItems, checkedHere: Set<String>) {
        guard record.status == .done else { return nil }
        let rows = items.items
            .map { MeetingActionItemRow(meetingID: record.id, item: $0) }
            .filter { !$0.item.isDone || checkedHere.contains($0.id) }
        guard !rows.isEmpty || !items.questions.isEmpty else { return nil }
        self.record = record
        self.rows = rows
        questions = items.questions
    }
}

/// The action items of a summary. The check state lives in `summary.md`
/// as GFM task lines, so Copy, Export and the command line carry it.
enum MeetingActionItems {
    /// The headings whose list items get a checkbox, case ignored.
    static let sectionNames: Set<String> = ["action items", "next steps", "next"]

    /// Every task line, in summary order.
    static func items(in markdown: String) -> [MeetingActionItem] {
        MarkdownOutline(markdown).tasks.compactMap { _, task in
            let key = key(of: task.text)
            return key.isEmpty ? nil : MeetingActionItem(text: task.text, isDone: task.isDone, key: key)
        }
    }

    /// One item per key, with the text of its first line, done when a line
    /// of it is done.
    static func uniqueItems(in markdown: String) -> [MeetingActionItem] {
        let all = items(in: markdown)
        let states = states(of: all)
        var seen: Set<String> = []
        return all.compactMap { item in
            seen.insert(item.key).inserted ? MeetingActionItem(text: item.text, isDone: states[item.key] ?? false, key: item.key) : nil
        }
    }

    /// The names of all headings, in lowercase.
    static func headings(in markdown: String) -> Set<String> {
        MarkdownOutline(markdown).headings
    }

    /// The list items under every heading named one of `names` (case
    /// ignored), in summary order. A section runs until a heading of the
    /// same or a higher level.
    static func sectionItems(named names: Set<String>, in markdown: String) -> [MeetingSectionItem] {
        var items: [MeetingSectionItem] = []
        MarkdownOutline(markdown).walkSections(named: Set(names.map { $0.lowercased() })) { _, line in
            switch line {
            case let .task(task) where !task.text.isEmpty:
                items.append(MeetingSectionItem(text: task.text, isDone: task.isDone))
            case let .item(item):
                items.append(MeetingSectionItem(text: item.text, isDone: false))
            default:
                break
            }
        }
        return items
    }

    /// The open list items under every heading named one of `names`, as
    /// `sectionItems`. An item under a done task is done with it.
    static func openSectionItems(named names: Set<String>, in markdown: String) -> [String] {
        var items: [String] = []
        var doneIndent: Int?
        MarkdownOutline(markdown).walkSections(named: Set(names.map { $0.lowercased() })) { _, line in
            switch line {
            case let .task(task), let .item(task):
                let indent = task.prefix.prefix { $0 == " " || $0 == "\t" }.count
                if let doneIndent, indent > doneIndent {
                    return
                }
                doneIndent = task.isDone ? indent : nil
                if !task.isDone, !task.text.isEmpty {
                    items.append(task.text)
                }
            case .heading:
                doneIndent = nil
            case .other:
                break
            }
        }
        return items
    }

    /// The summary that a model wrote, with each list item of an action
    /// section as a task line. Every task line whose key was done in
    /// `previous` is done; all others are open.
    static func marked(_ body: String, keepingChecksOf previous: String?) -> String {
        let done = previous.map { Set(items(in: $0).filter(\.isDone).map(\.key)) } ?? []
        var outline = MarkdownOutline(body)
        var tasks = outline.tasks
        outline.walkSections(named: sectionNames) { index, line in
            if case let .item(item) = line {
                tasks.append((index, item))
            }
        }
        for (index, var task) in tasks where !key(of: task.text).isEmpty {
            task.isDone = done.contains(key(of: task.text))
            outline.lines[index] = task.markdown
        }
        return outline.markdown
    }

    /// A summary with no task line, with each list item of an action section
    /// as an open task line; any other summary as it is.
    static func withCheckboxes(_ summary: String) -> String {
        MarkdownOutline(summary).tasks.isEmpty ? marked(summary, keepingChecksOf: nil) : summary
    }

    /// The markdown for a question to a model: no task marks, which a small
    /// model copies into its answer. A done task gets " (done)" at its end.
    static func withDoneInWords(_ markdown: String) -> String {
        MarkdownOutline(markdown).withDoneInWords
    }

    /// "Tom books the lab (done)." for the done item "Tom books the lab."
    static func saidDone(_ text: String) -> String {
        guard let stop = text.last, ".。।".contains(stop), !text.hasSuffix("..") else { return "\(text) (done)" }
        return "\(text.dropLast()) (done)\(stop)"
    }

    /// `markdown` with every task line of `key` set to `done`; nil when no
    /// line has the key.
    static func settingKey(_ markdown: String, _ key: String, done: Bool) -> String? {
        var outline = MarkdownOutline(markdown)
        return outline.set(key, done: done) ? outline.markdown : nil
    }

    /// The two texts are the same but for the state of task lines: a check
    /// is no edit of the summary.
    static func onlyChecksDiffer(_ first: String, _ second: String) -> Bool {
        first == second || MarkdownOutline(first).withOpenTasks == MarkdownOutline(second).withOpenTasks
    }

    /// The editor's change, `edit`, made on `base` while the draft became
    /// `latest`. A click that checks one line sets every line of its key. A
    /// key whose state changed from `base` to `latest` keeps the state of
    /// `latest`.
    static func reconciled(edit: String, base: String, latest: String) -> String {
        var outline = MarkdownOutline(edit)
        let before = states(of: items(in: base))
        if onlyChecksDiffer(base, edit) {
            let clicked = zip(MarkdownOutline(base).tasks, outline.tasks).filter { $0.task.isDone != $1.task.isDone }
            if clicked.count == 1, let task = clicked.first?.1.task {
                outline.set(key(of: task.text), done: task.isDone)
            }
        }
        if latest != base {
            for (key, done) in states(of: items(in: latest)) where before[key] != done {
                outline.set(key, done: done)
            }
        }
        return outline.markdown
    }

    /// `markdown` with the lines of each key with mixed states set to the
    /// key's state in `states`, or done when `states` has no such key.
    static func resolvingMixedKeys(_ markdown: String, by states: [String: Bool]) -> String {
        var lineStates: [String: Set<Bool>] = [:]
        for item in items(in: markdown) {
            lineStates[item.key, default: []].insert(item.isDone)
        }
        var outline = MarkdownOutline(markdown)
        for (key, found) in lineStates where found.count > 1 {
            outline.set(key, done: states[key] ?? true)
        }
        return outline.markdown
    }

    /// Each key and whether a line of it is done.
    static func states(of items: [MeetingActionItem]) -> [String: Bool] {
        items.reduce(into: [:]) { states, item in
            states[item.key] = (states[item.key] ?? false) || item.isDone
        }
    }

    /// The text of a task line without its markers; nil for a line that is
    /// not a task line.
    static func taskText(_ line: String) -> String? {
        TaskLine(task: line)?.text
    }

    /// The text of a list line without its list and task markers; nil for a
    /// line that is not a list item.
    static func itemText(_ line: String) -> String? {
        (TaskLine(task: line) ?? TaskLine(item: line))?.text
    }

    /// The text lowercased, with no diacritics, runs of white space as one
    /// space and no final period.
    static func key(of text: String) -> String {
        var key = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if key.hasSuffix(".") {
            key.removeLast()
        }
        return key
    }
}

/// The lines of a summary, each read once: headings, task lines and list
/// items outside fenced code.
private struct MarkdownOutline {
    enum Line {
        case heading(level: Int, name: String)
        case task(TaskLine)
        case item(TaskLine)
        case other
    }

    var lines: [String]
    private let parsed: [(index: Int, line: Line)]

    init(_ markdown: String) {
        lines = markdown.components(separatedBy: "\n")
        var parsed: [(Int, Line)] = []
        var fence: (mark: Character, count: Int)?
        for (index, line) in lines.enumerated() {
            var text = line.drop { $0 == " " || $0 == "\t" }
            if fence == nil {
                // A fence can open inside a list item: `- ```text`.
                while let length = TaskLine.markerLength(text) {
                    text = text.dropFirst(length).drop { $0 == " " }
                }
            }
            let run = text.prefix { $0 == text.first }
            if let open = fence {
                if run.first == open.mark, run.count >= open.count, text.dropFirst(run.count).allSatisfy(\.isWhitespace) {
                    fence = nil
                }
                continue
            }
            if let mark = run.first, mark == "`" || mark == "~", run.count >= 3 {
                fence = (mark, run.count)
                continue
            }
            parsed.append((index, Self.read(line)))
        }
        self.parsed = parsed
    }

    var markdown: String {
        lines.joined(separator: "\n")
    }

    var headings: Set<String> {
        Set(parsed.compactMap { _, line in
            if case let .heading(_, name) = line { name } else { nil }
        })
    }

    var tasks: [(index: Int, task: TaskLine)] {
        parsed.compactMap { index, line in
            if case let .task(task) = line { (index, task) } else { nil }
        }
    }

    /// The lines with every task open, to compare texts without their checks.
    var withOpenTasks: [String] {
        var lines = lines
        for (index, var task) in tasks {
            task.isDone = false
            lines[index] = task.markdown
        }
        return lines
    }

    var withDoneInWords: String {
        var lines = lines
        for (index, task) in tasks {
            lines[index] = "\(task.prefix)\(task.isDone ? MeetingActionItems.saidDone(task.text) : String(task.rest))"
        }
        return lines.joined(separator: "\n")
    }

    /// Sets every task line of `key`; false when no line has it.
    @discardableResult
    mutating func set(_ key: String, done: Bool) -> Bool {
        var found = false
        for (index, var task) in tasks where MeetingActionItems.key(of: task.text) == key {
            found = true
            task.isDone = done
            lines[index] = task.markdown
        }
        return found
    }

    /// Calls `visit` for each line of a section whose heading is named one
    /// of `names`, the heading first.
    func walkSections(named names: Set<String>, _ visit: (Int, Line) -> Void) {
        var level: Int?
        for (index, line) in parsed {
            if case let .heading(headingLevel, name) = line {
                if let open = level, headingLevel <= open {
                    level = nil
                }
                if level == nil, names.contains(name) {
                    level = headingLevel
                }
            }
            if level != nil {
                visit(index, line)
            }
        }
    }

    private static func read(_ line: String) -> Line {
        let text = line.trimmingCharacters(in: .whitespaces)
        let level = text.prefix { $0 == "#" }.count
        if (1 ... 6).contains(level), text.dropFirst(level).first?.isWhitespace ?? true {
            var name = text.dropFirst(level).trimmingCharacters(in: .whitespaces)
            let closing = name.reversed().prefix { $0 == "#" }.count
            if closing > 0, closing == name.count || name.dropLast(closing).last == " " {
                name = name.dropLast(closing).trimmingCharacters(in: .whitespaces)
            }
            if name.hasSuffix(":") {
                name.removeLast()
            }
            return .heading(level: level, name: name.trimmingCharacters(in: .whitespaces).lowercased())
        }
        if let task = TaskLine(task: line) {
            return .task(task)
        }
        if let item = TaskLine(item: line) {
            return .item(item)
        }
        return .other
    }
}

/// A list line, `- `, `* `, `+ `, `1. ` or `1) ` after an indent, as a task.
/// Writing it back changes only the task marker.
private struct TaskLine {
    /// The indent, the list marker and the spaces after it.
    let prefix: Substring
    var isDone: Bool
    /// The line after the task marker, as written.
    let rest: Substring

    var text: String {
        rest.trimmingCharacters(in: .whitespaces)
    }

    var markdown: String {
        "\(prefix)[\(isDone ? "x" : " ")] \(rest)"
    }

    /// A line with a task marker.
    init?(task line: String) {
        guard let (prefix, rest) = Self.listItem(line) else { return nil }
        let markers: [(String, Bool)] = [("[ ] ", false), ("[x] ", true), ("[X] ", true)]
        guard let (marker, done) = markers.first(where: { rest.hasPrefix($0.0) }) else { return nil }
        self.prefix = prefix
        isDone = done
        self.rest = rest.dropFirst(marker.count)
    }

    /// A list item with no task marker, as an open task.
    init?(item line: String) {
        guard let (prefix, rest) = Self.listItem(line), !rest.allSatisfy(\.isWhitespace) else { return nil }
        self.prefix = prefix
        isDone = false
        self.rest = rest
    }

    /// The length of the list marker that starts `text`: `-`, `*` or `+`, or
    /// 1 to 9 digits and `.` or `)`. Nil when no space follows it.
    static func markerLength(_ text: Substring) -> Int? {
        let digits = text.prefix { ("0" ... "9").contains($0) }
        let length: Int
        if let first = text.first, "-*+".contains(first) {
            length = 1
        } else if (1 ... 9).contains(digits.count), let mark = text.dropFirst(digits.count).first, mark == "." || mark == ")" {
            length = digits.count + 1
        } else {
            return nil
        }
        return text.dropFirst(length).first == " " ? length : nil
    }

    /// The prefix and the text after it; nil for a line that is not a list
    /// item, also for a thematic break such as `* * *`.
    private static func listItem(_ line: String) -> (Substring, Substring)? {
        let body = line.drop { $0 == " " || $0 == "\t" }
        guard let length = markerLength(body) else { return nil }
        let marks = body.filter { !$0.isWhitespace }
        if length == 1, marks.count >= 3, marks.allSatisfy({ $0 == body.first }) {
            return nil
        }
        let start = body.dropFirst(length).drop { $0 == " " }.startIndex
        return (line[..<start], line[start...])
    }
}
