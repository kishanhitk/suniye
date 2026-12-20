import Foundation
import SuniyeAnalytics

/// The checks that the user makes in one list of action items. A row shows
/// its new state at once and stays in the list, struck through, until the
/// list resets; it goes back when the save fails. Only the newest check of
/// a row ends its pending state.
@MainActor
@Observable
final class MeetingItemChecks {
    /// The rows that the user checked since the last reset.
    private(set) var checkedHere: Set<String> = []
    /// The state that a row shows from its check until the published states
    /// have the saved state.
    private var pending: [String: Pending] = [:]
    private var published: [String: Bool] = [:]

    private struct Pending {
        let done: Bool
        let check: UUID
        var isSaved = false
    }

    /// The state that a row shows: its pending check, else its saved state.
    func isDone(_ row: MeetingActionItemRow) -> Bool {
        pending[row.id]?.done ?? row.item.isDone
    }

    /// A check that ends after the reset changes nothing here.
    func reset() {
        checkedHere = []
        pending = [:]
    }

    /// The saved states of the rows, by row ID, each time the list reads
    /// them. A saved check stops showing its own state once they have it.
    func publish(_ rows: [MeetingActionItemRow]) {
        published = Dictionary(rows.map { ($0.id, $0.item.isDone) }, uniquingKeysWith: { first, _ in first })
        settle()
    }

    func toggle(_ row: MeetingActionItemRow, done: Bool, from place: MeetingActionItemPlace, meetings: MeetingCoordinator) {
        let check = UUID()
        pending[row.id] = Pending(done: done, check: check)
        if done {
            checkedHere.insert(row.id)
        }
        Task {
            let saved = await meetings.setActionItem(row.meetingID, key: row.item.key, done: done, from: place)
            guard pending[row.id]?.check == check else { return }
            if saved {
                pending[row.id]?.isSaved = true
                settle()
            } else {
                if done, !row.item.isDone {
                    checkedHere.remove(row.id)
                }
                pending[row.id] = nil
            }
        }
    }

    private func settle() {
        pending = pending.filter { id, check in
            !check.isSaved || published[id].map { $0 != check.done } == true
        }
    }
}
