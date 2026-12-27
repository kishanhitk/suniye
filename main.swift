import Foundation
import NaturalLanguage

// probe <texts.json> <out.jsonl>: for each text the words with their class and base form, and what the app's code makes of them.
struct Row: Encodable {
    let text: String
    let words: [[String]]
    let terms: [String]
    let search: [String]
    let noName: [String]
    let phrase: [String]
}
let texts = try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
let tagger = MeetingTerms.tagger()
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
var out = Data()
for text in texts {
    tagger.string = text
    var words: [[String]] = []
    tagger.enumerateTags(in: text.startIndex ..< text.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitPunctuation, .omitWhitespace]) { tag, range in
        let lemma = tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue
        words.append([String(text[range]), tag?.rawValue ?? "-", lemma ?? "-"])
        return true
    }
    out.append(try encoder.encode(Row(
        text: text,
        words: words,
        terms: MeetingTerms.terms(in: text, tagger: tagger).sorted(),
        search: MeetingTerms.terms(in: text, tagger: tagger, keepsAuxiliaries: false).sorted(),
        noName: MeetingTerms.nonNameWords(in: text, tagger: tagger).sorted(),
        phrase: MeetingTerms.phraseWords(in: text, tagger: tagger).sorted()
    )))
    out.append(0x0A)
}
try out.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
print(texts.count, "texts", ProcessInfo.processInfo.operatingSystemVersionString)
