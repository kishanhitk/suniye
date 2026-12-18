import Foundation

/// A part of a meeting that the user edits on its page.
enum MeetingTextPart: Hashable, CaseIterable {
    case title
    case notes
    case summary
    case transcript
    /// The last answer of an Ask, which the app writes, not the user.
    case answer
}

/// The saves of the text that the user edits on a meeting page. A burst of
/// typing writes once, after a short pause; a page change writes at once; a
/// quit waits for every save. The saves of one part run in the order they
/// were asked for, so an older text never lands after a newer one.
@MainActor
final class MeetingTextSaves {
    private struct Key: Hashable {
        let meetingID: UUID
        let part: MeetingTextPart
    }

    private struct Waiting {
        let save: () async -> Void
        let timer: Task<Void, Never>
    }

    private struct Running {
        let token: UUID
        let task: Task<Void, Never>
    }

    private let pause = Duration.milliseconds(750)
    private var waiting: [Key: Waiting] = [:]
    private var running: [Key: Running] = [:]

    /// Nothing waits and nothing runs.
    var isIdle: Bool {
        waiting.isEmpty && running.isEmpty
    }

    /// A save of this part of the meeting waits or runs.
    func hasWork(_ part: MeetingTextPart, of meetingID: UUID) -> Bool {
        let key = Key(meetingID: meetingID, part: part)
        return waiting[key] != nil || running[key] != nil
    }

    /// Keeps the newest text of a part. It saves after the pause, unless more
    /// typing comes first.
    func stage(_ part: MeetingTextPart, of meetingID: UUID, save: @escaping () async -> Void) {
        let key = Key(meetingID: meetingID, part: part)
        waiting[key]?.timer.cancel()
        let pause = pause
        let timer = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            self?.start(key)
        }
        waiting[key] = Waiting(save: save, timer: timer)
    }

    /// Saves a part now, with no pause: an edit that ended, such as a title
    /// after Return.
    func save(_ part: MeetingTextPart, of meetingID: UUID, save: @escaping () async -> Void) {
        stage(part, of: meetingID, save: save)
        start(Key(meetingID: meetingID, part: part))
    }

    /// Stages the text of an edit that goes on; saves the text of an edit
    /// that ended now.
    func edited(_ part: MeetingTextPart, of meetingID: UUID, ended: Bool, save: @escaping () async -> Void) {
        if ended {
            self.save(part, of: meetingID, save: save)
        } else {
            stage(part, of: meetingID, save: save)
        }
    }

    /// Starts the waiting saves of one meeting: its page goes away or shows
    /// another tab.
    func saveNow(_ meetingID: UUID) {
        for key in waiting.keys where key.meetingID == meetingID {
            start(key)
        }
    }

    /// Runs `operation` in the order of the saves of this part: after the
    /// save that waits, which starts now, and the one that runs. Unlike a
    /// save, it never replaces the save that waits.
    func run<T: Sendable>(_ part: MeetingTextPart, of meetingID: UUID, _ operation: @escaping @MainActor () async -> T) async -> T {
        let key = Key(meetingID: meetingID, part: part)
        start(key)
        let previous = running[key]?.task
        let work = Task { () -> T in
            await previous?.value
            return await operation()
        }
        let token = UUID()
        running[key] = Running(token: token, task: Task { [weak self] in
            _ = await work.value
            if self?.running[key]?.token == token {
                self?.running[key] = nil
            }
        })
        return await work.value
    }

    /// Returns when no save of one meeting waits or runs, also one that the
    /// user typed while a save ran: Regenerate and Transcribe Again read what
    /// the user typed.
    func finish(_ meetingID: UUID) async {
        while true {
            saveNow(meetingID)
            guard let next = running.first(where: { $0.key.meetingID == meetingID })?.value else { return }
            await next.task.value
        }
    }

    /// Returns when no save waits or runs: a quit.
    func finish() async {
        while true {
            for key in waiting.keys {
                start(key)
            }
            guard let next = running.values.first else { return }
            await next.task.value
        }
    }

    private func start(_ key: Key) {
        guard let entry = waiting.removeValue(forKey: key) else { return }
        entry.timer.cancel()
        let previous = running[key]?.task
        let token = UUID()
        let task = Task { [weak self] in
            await previous?.value
            await entry.save()
            if self?.running[key]?.token == token {
                self?.running[key] = nil
            }
        }
        running[key] = Running(token: token, task: task)
    }
}
