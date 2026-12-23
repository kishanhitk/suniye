// StoreProbe <out file>: what event stores see after the user answers the question of macOS about the Calendar.
// It runs until it is killed. Each store has a queue of its own, as in Suniye.
import AppKit
import EventKit

let path = CommandLine.arguments[1], started = Date()
FileManager.default.createFile(atPath: path, contents: nil)
let file = FileHandle(forWritingAtPath: path)!

@MainActor func say(_ text: String) {
    file.write(Data(String(format: "%6.1f  %@\n", Date().timeIntervalSince(started), text).utf8))
}

func status() -> String {
    switch EKEventStore.authorizationStatus(for: .event) {
    case .notDetermined: "not asked"
    case .fullAccess: "full access"
    case .denied: "denied"
    case .restricted: "restricted"
    case .writeOnly: "write only"
    @unknown default: "unknown"
    }
}

@MainActor final class Reader {
    let name: String
    nonisolated(unsafe) let store = EKEventStore()
    private let queue: DispatchQueue

    init(_ name: String) {
        self.name = name
        queue = DispatchQueue(label: name)
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in
            MainActor.assumeIsolated { say("  \(name): the store changed") }
        }
    }

    func read() async -> String {
        await withCheckedContinuation { continuation in
            queue.async {
                let calendars = self.store.calendars(for: .event)
                let events = calendars.isEmpty ? [] : self.store.events(matching: self.store.predicateForEvents(withStart: Date(), end: Date().addingTimeInterval(2 * 86_400), calendars: calendars))
                continuation.resume(returning: "\(self.name) \(calendars.count) calendars, \(events.count) events")
            }
        }
    }
}

@MainActor func readAll(_ readers: [Reader], _ when: String) async {
    var texts: [String] = []
    for reader in readers { texts.append(await reader.read()) }
    say("\(when): status \(status()); \(texts.joined(separator: "; "))")
}

@MainActor func run() async {
    say("at launch: status \(status())")
    let asks = Reader("[asks]"), resets = Reader("[reset]"), waits = Reader("[waits 5 s]")
    var answer = "?"
    do { answer = "\(try await asks.store.requestFullAccessToEvents())" } catch { answer = "error \(error.localizedDescription)" }
    say("the answer is \(answer), status \(status())")
    let answered = Date()
    resets.store.reset()
    let new = Reader("[new]")
    await readAll([asks, resets, new], "0 s")
    for second in [0.5, 1, 2, 5, 10, 20, 32, 45, 62] {
        try? await Task.sleep(for: .seconds(max(0, answered.addingTimeInterval(second).timeIntervalSinceNow)))
        await readAll(second < 5 ? [asks, resets, new] : [asks, resets, new, waits], "\(second) s")
    }
    await readAll([Reader("[new now]")], "a store of this moment")
    asks.store.refreshSourcesIfNecessary()
    try? await Task.sleep(for: .seconds(2))
    await readAll([asks], "after refreshSourcesIfNecessary")
    asks.store.reset()
    await readAll([asks], "after reset")
    // Then the user changes the access in System Settings.
    var last = status()
    while true {
        try? await Task.sleep(for: .seconds(1))
        guard status() != last else { continue }
        last = status()
        say("the status changed to \(last)")
        let later = Reader("[new after the change]")
        for second in [0, 1, 5, 20] {
            try? await Task.sleep(for: .seconds(second))
            await readAll([asks, waits, later], "\(second) s more")
        }
    }
}

NSApplication.shared.setActivationPolicy(.accessory)
Task { @MainActor in await run() }
NSApplication.shared.run()
