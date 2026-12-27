// calmove: moves the next event with this title to a new start through EventKit, keeps its length, and prints the
// event as the store reads it after the save. For a disposable machine: macOS asks for full calendar access once.
// calmove <title> <seconds since 1970 of the new start>
import EventKit

let arguments = CommandLine.arguments
guard arguments.count == 3, let start = Double(arguments[2]) else {
    print("usage: calmove <title> <seconds since 1970 of the new start>")
    exit(2)
}
setvbuf(stdout, nil, _IOLBF, 0)
print("calendar access before: \(EKEventStore.authorizationStatus(for: .event).rawValue)")
let store = EKEventStore()
let access = DispatchSemaphore(value: 0)
var allowed = false
store.requestFullAccessToEvents { granted, error in
    allowed = granted
    if let error { print("access error: \(error.localizedDescription)") }
    access.signal()
}
access.wait()
guard allowed else {
    print("no calendar access")
    exit(1)
}
let now = Date()
let range = store.predicateForEvents(withStart: now.addingTimeInterval(-3_600), end: now.addingTimeInterval(2 * 86_400), calendars: nil)
guard let event = store.events(matching: range).filter({ $0.title == arguments[1] }).sorted(by: { $0.startDate < $1.startDate }).first else {
    print("no event \(arguments[1])")
    exit(1)
}
let length = event.endDate.timeIntervalSince(event.startDate)
let before = event.startDate!
event.startDate = Date(timeIntervalSince1970: start)
event.endDate = event.startDate.addingTimeInterval(length)
do {
    try store.save(event, span: .thisEvent, commit: true)
} catch {
    print("save error: \(error.localizedDescription)")
    exit(1)
}
let fresh = EKEventStore()
let saved = fresh.event(withIdentifier: event.eventIdentifier)
print("moved \(arguments[1]) from \(before) to \(saved?.startDate.description ?? "nothing"), id \(event.eventIdentifier ?? "-")")
