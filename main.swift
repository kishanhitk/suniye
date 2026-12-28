import Foundation
import NaturalLanguage

struct Input: Decodable { let texts: [String]; let replies: [String] }
let input = try JSONDecoder().decode(Input.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
var out: [[String: Any]] = []
for text in input.texts {
    let body = text.replacing(/(?m)^\s*#.*/, with: "")
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(body.replacing("₹", with: ""))
    var h: [String: Double] = [:]
    for (k, v) in recognizer.languageHypotheses(withMaximum: 30) { h[k.rawValue] = v }
    out.append(["h": h, "tells": body.contains(/\b(?:\p{Ll}{4}|\p{Lo})/), "caseless": body.contains(/\p{Lo}/), "foreignLetters": body.contains(/[\p{L}--\p{Script=Latin}]/)])
}
let replies = input.replies.map { NLLanguageRecognizer.dominantLanguage(for: $0)?.rawValue ?? "-" }
try JSONSerialization.data(withJSONObject: ["texts": out, "replies": replies]).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
print(ProcessInfo.processInfo.operatingSystemVersionString, out.count, replies.count)
