import Foundation

// The rows of a table through the Swift code: "question<TAB>first<TAB>last<TAB>what is left<TAB>phrase". Usage: report <questions.txt>, or report -q <question>...
var calendar = Calendar(identifier: .gregorian)
let environment = ProcessInfo.processInfo.environment
let week = environment["WEEK"] ?? "monday"
calendar.timeZone = TimeZone(identifier: environment["ZONE"] ?? "Asia/Kolkata")!
calendar.firstWeekday = week == "sunday" ? 1 : 2
calendar.locale = Locale(identifier: week == "sunday" ? "en_US" : "en_IN")
let parts = (environment["TODAY"] ?? "2026-02-02").split(separator: "-").map { Int($0)! }
let now = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 18))!
let format = DateFormatter()
format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = calendar.timeZone; format.dateFormat = environment["CLOCK"] == nil ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
let arguments = CommandLine.arguments
let lines = arguments[1] == "-q" ? Array(arguments[2...]) : try String(contentsOfFile: arguments[1], encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
for line in lines {
    if let time = MeetingReportTime(in: line, now: now, calendar: calendar) {
        let first = time.interval.start == .distantPast ? "open" : format.string(from: time.interval.start)
        print("\(line)\t\(first)\t\(format.string(from: environment["CLOCK"] == nil ? calendar.date(byAdding: .hour, value: -1, to: time.interval.end)! : time.interval.end))\t\(time.question)\t\(time.phrase)")
    } else {
        print("\(line)\t-\t-\t\t")
    }
}
