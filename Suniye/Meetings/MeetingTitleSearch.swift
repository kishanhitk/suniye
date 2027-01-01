/// Finds the meeting titles that a text holds as whole words: "Release 1" is
/// in "Release 1 ships." but not in "Release 10 ships.". Each title is filed
/// under the run of letters and digits of it that the fewest titles have, and
/// a text is checked only against the titles filed under its runs and the
/// titles with no run.
struct MeetingTitleSearch {
    private var titlesByRun: [String: [String]] = [:]
    /// Titles with no letter and no digit, checked against each text.
    private var runless: [String] = []

    /// Titles that Swift takes as equal but that differ in their Unicode
    /// scalars, as "é" and "e" with U+0301, stay apart: the search is literal.
    init(_ titles: some Sequence<String>) {
        var spellings = Set<[UInt8]>()
        let distinct = titles.filter { spellings.insert(Array($0.utf8)).inserted }
        let runs = distinct.map { Set(Self.runs(in: $0)) }
        var counts: [String: Int] = [:]
        for run in runs.joined() {
            counts[run, default: 0] += 1
        }
        for (title, runs) in zip(distinct, runs) {
            if let run = runs.min(by: { (counts[$0] ?? 0, $0) < (counts[$1] ?? 0, $1) }) {
                titlesByRun[run, default: []].append(title)
            } else {
                runless.append(title)
            }
        }
    }

    /// The titles that `text` holds as whole words, each in its own spelling.
    func titles(in text: String) -> [String] {
        let scalars = Array(text.unicodeScalars)
        return (Set(Self.runs(in: text)).flatMap { titlesByRun[$0] ?? [] } + runless).filter { Self.holds(scalars, whole: Array($0.unicodeScalars)) }
    }

    /// True when `title` is in `text` with no letter or digit right before
    /// or after it. The scalars must be the same: "é" as one scalar is not
    /// "e" with U+0301.
    static func holds(_ text: String, whole title: String) -> Bool {
        holds(Array(text.unicodeScalars), whole: Array(title.unicodeScalars))
    }

    private static func holds(_ text: [Unicode.Scalar], whole title: [Unicode.Scalar]) -> Bool {
        guard !title.isEmpty, title.count <= text.count else { return false }
        return (0 ... text.count - title.count).contains { start in
            let end = start + title.count
            return (start == 0 || !isLetterOrDigit(text[start - 1])) && (end == text.count || !isLetterOrDigit(text[end])) && text[start ..< end].elementsEqual(title)
        }
    }

    /// The runs of letters and digits. A Hindi vowel sign also ends a run.
    /// Each run of a title that a text holds as whole words is also a run of
    /// the text.
    private static func runs(in text: String) -> [String] {
        var runs: [String] = []
        var run = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if isLetterOrDigit(scalar) {
                run.append(scalar)
            } else if !run.isEmpty {
                runs.append(String(run))
                run = String.UnicodeScalarView()
            }
        }
        if !run.isEmpty {
            runs.append(String(run))
        }
        return runs
    }

    private static func isLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber: true
        default: false
        }
    }
}
