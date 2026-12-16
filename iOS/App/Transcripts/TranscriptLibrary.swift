import Foundation
import Observation
import os

/// The transcripts that the app shows, newest first. It reads them again when the keyboard adds
/// one and when the app comes to the front.
@Observable
final class TranscriptLibrary {
    private(set) var transcripts: [Transcript] = []
    @ObservationIgnored private let files: TranscriptFiles?
    /// Counts the app's own changes, so that a read that a change overtook is read again.
    @ObservationIgnored private var changes = 0

    init(store: TranscriptStore? = TranscriptStore()) {
        files = store.map(TranscriptFiles.init)
    }

    func reload() async {
        guard let files else { return }
        while true {
            let mark = changes
            let read = await files.all()
            if mark == changes {
                transcripts = read
                return
            }
        }
    }

    /// Saves a dictation that the app took, and returns when its file is written.
    func save(_ transcript: Transcript) async {
        changes += 1
        transcripts.insert(transcript, at: 0)
        await files?.changed("saved") { try $0.add(transcript) }
    }

    /// Puts Magic Format's text in a saved transcript, and returns when its file is written.
    /// Returns false, and saves nothing, when the user deleted the transcript meanwhile.
    func replace(_ transcript: Transcript) async -> Bool {
        guard let index = transcripts.firstIndex(where: { $0.id == transcript.id }) else { return false }
        guard transcripts[index] != transcript else { return true }
        changes += 1
        transcripts[index] = transcript
        await files?.changed("saved") { try $0.replace(transcript) }
        return true
    }

    func delete(_ transcript: Transcript) {
        changes += 1
        transcripts.removeAll { $0.id == transcript.id }
        files?.change("deleted") {
            try $0.remove(transcript.id)
            RemoteDictation.clearWaiting(transcript.id)
        }
    }

    func deleteAll() {
        changes += 1
        transcripts = []
        files?.change("deleted") {
            try $0.removeAll()
            RemoteDictation.setWaiting(nil)
        }
    }

    /// The transcripts that hold `query`, grouped by day, newest first.
    func days(matching query: String) -> [TranscriptDay] {
        let query = query.trimmingCharacters(in: .whitespaces)
        let shown = query.isEmpty ? transcripts : transcripts.filter { $0.text.localizedStandardContains(query) }
        let calendar = Calendar.current
        var days: [TranscriptDay] = []
        for transcript in shown {
            let day = calendar.startOfDay(for: transcript.date)
            if days.last?.id == day {
                days[days.count - 1].transcripts.append(transcript)
            } else {
                days.append(TranscriptDay(id: day, transcripts: [transcript]))
            }
        }
        return days
    }
}

struct TranscriptDay: Identifiable {
    /// The start of the day.
    let id: Date
    var transcripts: [Transcript]

    var title: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(id) { return String(localized: "Today") }
        if calendar.isDateInYesterday(id) { return String(localized: "Yesterday") }
        let sameYear = calendar.isDate(id, equalTo: .now, toGranularity: .year)
        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.wide).day()
        return id.formatted(sameYear ? style : style.year())
    }
}

/// The transcript files, changed and read off the main actor one at a time, in the order in which
/// the calls start.
private nonisolated final class TranscriptFiles: Sendable {
    private static let log = Logger(category: "transcripts")
    private let store: TranscriptStore
    private let queue = DispatchQueue(label: "dev.suniye.ios.transcripts")

    init(store: TranscriptStore) {
        self.store = store
    }

    func all() async -> [Transcript] {
        await withCheckedContinuation { continuation in
            queue.async { [store] in continuation.resume(returning: store.all()) }
        }
    }

    /// Starts the change after the calls before it. A failure goes to the log as "The transcript
    /// was not `what`".
    func change(_ what: StaticString, _ change: @escaping @Sendable (TranscriptStore) throws -> Void) {
        queue.async { [store] in Self.run(what, change, on: store) }
    }

    /// As `change`, and returns when the change is done.
    func changed(_ what: StaticString, _ change: @escaping @Sendable (TranscriptStore) throws -> Void) async {
        await withCheckedContinuation { continuation in
            queue.async { [store] in
                Self.run(what, change, on: store)
                continuation.resume()
            }
        }
    }

    private static func run(_ what: StaticString, _ change: (TranscriptStore) throws -> Void, on store: TranscriptStore) {
        do {
            try change(store)
        } catch {
            log.error("The transcript was not \(what, privacy: .public): \(error, privacy: .public)")
        }
    }
}
