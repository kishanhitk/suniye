import AppKit
import SwiftUI

struct MeetingActionFailure: Equatable {
    let title: String
    let message: String
}

/// Meeting commands for the list and the page, and the dialogs they open.
@MainActor
@Observable
final class MeetingActions {
    /// Delete Immediately in the Trash, waiting for its answer.
    var deletingFromTrash: MeetingRecord?
    /// Empty Trash, waiting for its answer: the meetings that the Trash
    /// showed at the click.
    var emptyingTrash: [MeetingRecord]?
    var askingTranscribeAgain: MeetingRecord?
    var replacingSummary: SummaryReplacement?
    var failure: MeetingActionFailure?
    var editingTemplates = false
    /// The meeting of the Link to Event sheet.
    var linking: MeetingRecord?
    var emailing: FollowUpEmail?
    /// Add to Reminders found no access.
    var askingRemindersAccess = false
    var namingFolder: FolderNaming?
    /// Delete Folder, waiting for its answer.
    var deletingFolder: MeetingFolder?

    /// The name sheet of New Folder or Rename Folder.
    enum FolderNaming: Identifiable {
        /// From a meeting's menu, Create also adds the meeting.
        case new(adding: UUID?)
        case rename(MeetingFolder)

        var id: String {
            switch self {
            case let .new(adding): "new-\(adding?.uuidString ?? "")"
            case let .rename(folder): "rename-\(folder.id.uuidString)"
            }
        }
    }

    /// One opening of the follow-up email sheet: each one starts from a new draft.
    struct FollowUpEmail: Identifiable {
        let id = UUID()
        let record: MeetingRecord
        /// Written once here: SwiftUI makes the sheet's editor again on each
        /// render of the list and keeps only the first one.
        let body: String

        init(record: MeetingRecord, summary: String) {
            self.record = record
            body = MeetingFollowUpEmail.body(summary: summary)
        }
    }

    /// Regenerate on a summary that the user edited, waiting for its answer.
    struct SummaryReplacement: Equatable {
        let meetingID: UUID
        let templateID: String?
        let templateName: String
    }

    func startMeeting(_ meetings: MeetingCoordinator) {
        Task {
            do {
                try await meetings.startMeeting(source: .manual)
                if let live = meetings.live {
                    meetings.openMeetingID = live.id
                }
            } catch {
                failure = MeetingActionFailure(title: "Couldn’t start the recording", message: error.localizedDescription)
            }
        }
    }

    /// Continue Recording: the meeting records again, and its page opens.
    func continueRecording(_ record: MeetingRecord, meetings: MeetingCoordinator) {
        Task {
            do {
                try await meetings.continueRecording(record.id)
                meetings.openMeetingID = record.id
            } catch {
                failure = MeetingActionFailure(title: "Couldn’t start the recording", message: error.localizedDescription)
            }
        }
    }

    /// A Coming up row: the event's page, or its recording.
    func open(_ event: MeetingEvent, meetings: MeetingCoordinator) {
        Task {
            do {
                try await meetings.openEvent(event)
            } catch {
                failure = MeetingActionFailure(title: "Couldn’t open the event", message: error.localizedDescription)
            }
        }
    }

    /// Join and Record, or Record for an event without a call link, then
    /// the page of the recording.
    func record(_ event: MeetingEvent, meetings: MeetingCoordinator) {
        Task {
            await meetings.startRecording(for: event, joins: true)
            if let live = meetings.live, live.record.event?.id == event.id {
                meetings.openMeetingID = live.id
            }
        }
    }

    /// Writes the summary again with `templateID`, or with its template when
    /// nil. A summary that the user edited is replaced only after a question.
    func regenerateSummary(_ id: UUID, templateID: String? = nil, meetings: MeetingCoordinator) {
        Task {
            guard await !meetings.regenerateUnlessEdited(id, templateID: templateID),
                  let current = templateID ?? meetings.record(id)?.templateID else { return }
            replacingSummary = SummaryReplacement(meetingID: id, templateID: templateID, templateName: await meetings.templates.name(of: current))
        }
    }

    func moveToTrash(_ record: MeetingRecord, meetings: MeetingCoordinator) {
        Self.endEditing()
        Task {
            do {
                try await meetings.moveToTrash(record.id)
            } catch {
                failure = Self.trashFailure(error)
            }
        }
    }

    /// Ends the edit of every text field, so the typed text has its save
    /// queued: before a quit or a move to the Trash.
    static func endEditing() {
        for window in NSApp.windows {
            window.makeFirstResponder(nil)
        }
    }

    /// What a failed Move to Trash says.
    static func trashFailure(_ error: Error) -> MeetingActionFailure {
        guard case let MeetingTrashError.unsaved(part, cause) = error else {
            let cause = if case let MeetingTrashError.notMoved(cause) = error { cause } else { error }
            return MeetingActionFailure(title: "Couldn’t move the meeting to the Trash", message: cause.localizedDescription)
        }
        let title = switch part {
        case .title: "Couldn’t save the title"
        case .notes: "Couldn’t save your notes"
        case .summary: "Couldn’t save your summary"
        case .transcript: "Couldn’t save the transcript"
        case .answer: "Couldn’t save the answer"
        }
        return MeetingActionFailure(title: title, message: cause.localizedDescription)
    }

    func restore(_ record: MeetingRecord, meetings: MeetingCoordinator) {
        Task {
            do {
                try await meetings.restore(record.id)
            } catch {
                failure = MeetingActionFailure(title: "Couldn’t restore the meeting", message: error.localizedDescription)
            }
        }
    }

    static func deleteQuestion(title: String) -> String {
        "Delete “\(title)”?"
    }

    static let deleteMessage = "This deletes the summary, notes, transcript and audio. You can’t undo it."

    static func emptyTrashMessage(count: Int) -> String {
        let meetings = count == 1 ? "1 meeting" : "\(count) meetings"
        return "This deletes \(meetings) with their summaries, notes, transcripts and audio. You can’t undo it."
    }

    /// Asks once the typed text is saved, so the question knows about the
    /// edits that a new transcript would replace.
    func askTranscribeAgain(_ record: MeetingRecord, meetings: MeetingCoordinator) {
        Task {
            await meetings.textSaves.finish(record.id)
            askingTranscribeAgain = meetings.record(record.id) ?? record
        }
    }

    func export(_ record: MeetingRecord, meetings: MeetingCoordinator) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(record.title).md"
        panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await meetings.export(record, to: url)
            } catch {
                AppLogger.shared.log(.error, "meeting export failed error=\(error.localizedDescription)")
                failure = MeetingActionFailure(title: "Couldn’t export the meeting", message: error.localizedDescription)
            }
        }
    }

    static func transcribeAgainMessage(model: String?, edited: Bool) -> String {
        let transcript = model.map { "A new transcript from \($0)" } ?? "A new transcript"
        let replaced = edited ? "replaces the current one and your edits to it." : "replaces the current one."
        return "\(transcript) \(replaced) Notes and the summary stay."
    }

    /// `summary` is the text that the page shows; nil reads the saved one.
    func followUpEmail(_ record: MeetingRecord, summary: String?, meetings: MeetingCoordinator) {
        Task {
            do {
                let text: String
                if let summary {
                    text = summary
                } else {
                    text = try await meetings.savedSummary(of: record.id)
                }
                guard let current = meetings.record(record.id) else { return }
                emailing = FollowUpEmail(record: current, summary: text)
            } catch {
                AppLogger.shared.log(.error, "meeting summary read failed id=\(record.id.uuidString) error=\(error.localizedDescription)")
                failure = MeetingActionFailure(title: "Couldn’t read the summary", message: error.localizedDescription)
            }
        }
    }

    /// A question of the page's Ask field or Ask Again. A request for the
    /// follow-up email opens its sheet with the page's summary, or says why
    /// it cannot; any other question goes to `send`. True when the field can
    /// clear.
    func ask(_ request: MeetingAskRequest, about record: MeetingRecord, isLive: Bool, meetings: MeetingCoordinator, send: (MeetingAskRequest) -> Bool) -> Bool {
        let recipients = MeetingFollowUpEmail.recipients(of: record.event, people: meetings.people)
        guard case let .question(question) = request, MeetingEmailRequest.matches(question, onlyOther: recipients.count == 1 ? recipients[0].name : nil) else {
            return send(request)
        }
        let drafts = meetings.summaryDrafts
        let summary = drafts.text(record.id)
        if isLive {
            failure = Self.emailFailure("The email comes from the summary. Ask again when the meeting ends.")
        } else if record.status == .summarizing || summary == nil && drafts.isReading(record.id) {
            failure = Self.emailFailure("The summary isn’t ready yet. Ask again when it’s done.")
        } else if record.status == .done, drafts.isUnreadable(record.id) {
            failure = MeetingActionFailure(title: "Couldn’t read the summary", message: "Open the meeting again to try again.")
        } else if record.status == .done, let summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            emailing = FollowUpEmail(record: record, summary: summary)
            return true
        } else {
            failure = Self.emailFailure("This meeting has no summary. The email comes from the summary.")
        }
        return false
    }

    private static func emailFailure(_ message: String) -> MeetingActionFailure {
        MeetingActionFailure(title: "Couldn’t write the follow-up email", message: message)
    }

    /// Add to Folder: adds the meeting to the folder, or takes it out.
    func setFolder(_ folderID: UUID, contains: Bool, for meetingID: UUID, meetings: MeetingCoordinator) {
        Task {
            do {
                try await meetings.setFolder(folderID, contains: contains, for: meetingID)
            } catch {
                failure = MeetingActionFailure(title: "Couldn’t change the folder", message: error.localizedDescription)
            }
        }
    }

    /// Add Future Meetings, or Not Now and Stop Adding with `adds` false.
    /// False when the change is not saved.
    @discardableResult
    func answerSeries(_ seriesID: String, adds: Bool, in folderID: UUID, meetings: MeetingCoordinator) async -> Bool {
        do {
            try await meetings.decideFutureMeetings(of: seriesID, in: folderID, adds: adds)
            return true
        } catch {
            failure = MeetingActionFailure(title: "Couldn’t change the folder", message: error.localizedDescription)
            return false
        }
    }

    func revealInFinder(_ record: MeetingRecord, meetings: MeetingCoordinator) {
        NSWorkspace.shared.activateFileViewerSelecting([meetings.store.folder(for: record.id)])
    }

    func addToReminders(_ id: UUID, key: String, meetings: MeetingCoordinator) {
        Task {
            switch await meetings.reminderSync.add(id, key: key) {
            case .added, .meetingDeleted:
                break
            case .noAccess:
                askingRemindersAccess = true
            case .notAdded:
                failure = MeetingActionFailure(title: "Couldn’t add to Reminders", message: "The summary changed. Try again.")
            case let .failed(error):
                failure = MeetingActionFailure(title: "Couldn’t add to Reminders", message: error.localizedDescription)
            }
        }
    }

    /// No documented link opens one reminder.
    static func openRemindersApp() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.reminders") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    static func openRemindersSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") else { return }
        NSWorkspace.shared.open(url)
    }
}

extension View {
    func meetingActionDialogs(_ actions: MeetingActions, meetings: MeetingCoordinator) -> some View {
        modifier(MeetingActionDialogs(actions: actions, meetings: meetings))
    }
}

private struct MeetingActionDialogs: ViewModifier {
    @Bindable var actions: MeetingActions
    let meetings: MeetingCoordinator

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                actions.deletingFromTrash.map { MeetingActions.deleteQuestion(title: $0.title) } ?? "",
                isPresented: Binding(get: { actions.deletingFromTrash != nil }, set: { if !$0 { actions.deletingFromTrash = nil } }),
                presenting: actions.deletingFromTrash
            ) { record in
                Button("Delete", role: .destructive) {
                    Task {
                        do {
                            try await meetings.deleteFromTrash(record)
                        } catch {
                            AppLogger.shared.log(.error, "meeting delete failed id=\(record.id.uuidString) error=\(error.localizedDescription)")
                            actions.failure = MeetingActionFailure(title: "Couldn’t delete the meeting", message: error.localizedDescription)
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(MeetingActions.deleteMessage)
            }
            .alert(
                "Empty the Trash?",
                isPresented: Binding(get: { actions.emptyingTrash != nil }, set: { if !$0 { actions.emptyingTrash = nil } }),
                presenting: actions.emptyingTrash
            ) { shown in
                Button("Empty Trash") {
                    Task {
                        do {
                            try await meetings.emptyTrash(shown)
                        } catch {
                            actions.failure = MeetingActionFailure(title: "Couldn’t empty the Trash", message: error.localizedDescription)
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { shown in
                Text(MeetingActions.emptyTrashMessage(count: shown.count))
            }
            .alert(
                actions.askingTranscribeAgain.map { "Transcribe “\($0.title)” again?" } ?? "",
                isPresented: Binding(get: { actions.askingTranscribeAgain != nil }, set: { if !$0 { actions.askingTranscribeAgain = nil } }),
                presenting: actions.askingTranscribeAgain
            ) { record in
                Button("Transcribe Again") { meetings.transcribeAgain(record.id) }
                Button("Cancel", role: .cancel) {}
            } message: { record in
                Text(MeetingActions.transcribeAgainMessage(model: meetings.transcriptModelName, edited: record.transcriptEditedAt != nil))
            }
            .alert(
                "Replace your edited summary?",
                isPresented: Binding(get: { actions.replacingSummary != nil }, set: { if !$0 { actions.replacingSummary = nil } }),
                presenting: actions.replacingSummary
            ) { replacement in
                Button("Replace") {
                    Task { await meetings.regenerate(replacement.meetingID, templateID: replacement.templateID) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { replacement in
                Text("A new summary with the \(replacement.templateName) template replaces your changes.")
            }
            .alert(
                actions.failure?.title ?? "",
                isPresented: Binding(get: { actions.failure != nil }, set: { if !$0 { actions.failure = nil } }),
                presenting: actions.failure
            ) { _ in
                Button("OK") {}
            } message: { failure in
                Text(failure.message)
            }
            .alert("Suniye can’t use Reminders", isPresented: $actions.askingRemindersAccess) {
                Button("Open System Settings") { MeetingActions.openRemindersSettings() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Turn on Suniye in System Settings › Privacy & Security › Reminders.")
            }
            .sheet(isPresented: $actions.editingTemplates) {
                MeetingTemplateEditor(meetings: meetings)
            }
            .sheet(item: $actions.linking) { record in
                MeetingLinkSheet(meetings: meetings, record: record)
            }
            .sheet(item: $actions.emailing) { email in
                MeetingFollowUpEmailSheet(meetings: meetings, record: email.record, body: email.body)
            }
            .sheet(item: $actions.namingFolder) { naming in
                MeetingFolderNameSheet(meetings: meetings, naming: naming)
            }
            .alert(
                actions.deletingFolder.map { "Delete the folder “\($0.name)”?" } ?? "",
                isPresented: Binding(get: { actions.deletingFolder != nil }, set: { if !$0 { actions.deletingFolder = nil } }),
                presenting: actions.deletingFolder
            ) { folder in
                Button("Delete Folder", role: .destructive) {
                    Task {
                        do {
                            try await meetings.deleteFolder(folder.id)
                        } catch {
                            actions.failure = MeetingActionFailure(title: "Couldn’t delete the folder", message: error.localizedDescription)
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The meetings stay in your library.")
            }
    }
}

/// The More menu of a meeting, and the context menu of its row.
struct MeetingMenuItems: View {
    let record: MeetingRecord
    let meetings: MeetingCoordinator
    let actions: MeetingActions
    let isLive: Bool
    var includesOpen = false
    /// The summary that the page shows, with edits that are not saved yet.
    var summary: String?

    var body: some View {
        if includesOpen {
            Button("Open Meeting") { meetings.openMeetingID = record.id }
            Divider()
        }
        if !isLive {
            if meetings.canOffer(record) {
                Button("Continue Recording") { actions.continueRecording(record, meetings: meetings) }
                    .disabled(!meetings.canContinue(record))
            }
            Button("Export as Markdown…") { actions.export(record, meetings: meetings) }
            if record.status == .done {
                Button("Follow-up Email…") { actions.followUpEmail(record, summary: summary, meetings: meetings) }
            }
            if meetings.hasWholeAudio(record) {
                Button("Transcribe Again…") { actions.askTranscribeAgain(record, meetings: meetings) }
                    .disabled(!meetings.canTranscribeAgain(record))
            }
        }
        Button("Show in Finder") { actions.revealInFinder(record, meetings: meetings) }
        MeetingAddToFolderMenu(meetingID: record.id, meetings: meetings, actions: actions)
        if record.status != .planned, meetings.agenda.isConnected || record.event != nil {
            Divider()
            if meetings.agenda.isConnected {
                Button(record.event == nil ? "Link to Event…" : "Link to Another Event…") { actions.linking = record }
            }
            if record.event != nil {
                Button("Unlink Event") {
                    Task { await meetings.link(record.id, to: nil) }
                }
            }
            if let seriesID = record.event?.seriesID {
                let earlier = meetings.series(seriesID, before: record.startedAt).prefix(MeetingEventPage.seriesCount)
                if !earlier.isEmpty {
                    Menu("Earlier in This Series") {
                        ForEach(Array(earlier)) { meeting in
                            Button(seriesItemTitle(meeting)) { meetings.openMeetingID = meeting.id }
                        }
                    }
                }
            }
        }
        if !isLive {
            Divider()
            Button("Move to Trash") { actions.moveToTrash(record, meetings: meetings) }
                .disabled(!meetings.canMoveToTrash(record))
        }
    }
}

/// "Tue, 17 Nov · 41 min"
private func seriesItemTitle(_ record: MeetingRecord) -> String {
    return [MeetingDayText.withWeekday(record.startedAt), record.meetingLength.map(MeetingDurationText.text)].compactMap { $0 }.joined(separator: " · ")
}

/// The words of Mute Microphone, on the pill and the meeting page.
enum MeetingMute {
    static let muteTitle = "Mute Microphone"
    static let unmuteTitle = "Unmute Microphone"
    static let help = "Mute Microphone\nSuniye stops recording your microphone. The call still hears you."
}

/// Recorded time, without the pauses: "12:04", or "1:02:31".
struct MeetingTimer: View {
    let session: MeetingSession

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(numbers: MeetingTranscript.clock(session.elapsed(at: context.date)))
                .font(AppTypography.body)
        }
    }
}
