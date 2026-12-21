import Foundation
import SuniyeControl

extension ControlRouter {
    func listMeetings(_ params: ListParams) throws -> MeetingsListResult {
        var records = meetings.recordedMeetings
        if let since = params.since {
            records = records.filter { $0.startedAt >= since }
        }
        if params.all != true {
            records = Array(records.prefix(try Self.limit(params.limit)))
        }
        return MeetingsListResult(meetings: records.map(Self.item))
    }

    /// The meeting page's text: what the page shows, with typed text saved first.
    func showMeeting(_ params: MeetingShowParams) async throws -> MeetingShowResult {
        let id = try meeting(params.id).id
        await meetings.textSaves.finish(id)
        guard let record = currentRecord(id) else {
            throw ControlError(.notFound, "The meeting was deleted.")
        }
        var result = MeetingShowResult(
            id: Self.idText(id),
            title: record.title,
            status: Self.kebabCase(record.status.rawValue),
            part: params.part,
            hasSummary: record.status == .done
        )
        switch params.part {
        case .summary:
            result.summary = try await summaryNow(of: id) ?? ""
        case .notes:
            result.notes = try await notesNow(of: id)
        case .transcript:
            guard record.transcriptDeletedAt == nil else {
                throw ControlError(.notFound, "The transcript of this meeting was deleted.")
            }
            let segments = try await transcriptNow(of: id)
            result.lines = Self.lines(of: record, segments: segments, fromMs: params.fromMs, toMs: params.toMs)
        case .all:
            result.markdown = MeetingExport.markdown(
                record: record,
                summary: try await summaryNow(of: id),
                notes: try await notesNow(of: id),
                segments: try await transcriptNow(of: id)
            )
        }
        return result
    }

    /// The same match as the search field of the Meetings page: the title,
    /// or a line of the summary, the notes or the transcript.
    func searchMeetings(_ params: SearchParams) async throws -> MeetingsSearchResult {
        let query = params.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            throw ControlError(.invalidValue, "Give the text to search for.")
        }
        let limit = try Self.limit(params.limit)
        var matches: [MeetingMatch] = []
        for record in meetings.recordedMeetings where matches.count < limit {
            let line: String?
            if record.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                line = record.title
            } else {
                line = await meetings.listText(for: record.id).line(matching: query)
            }
            if let line {
                matches.append(MeetingMatch(id: Self.idText(record.id), title: record.title, startedAt: record.startedAt, line: line))
            }
        }
        return MeetingsSearchResult(matches: matches)
    }

    func renameMeeting(_ params: MeetingRenameParams) async throws -> MeetingResult {
        let record = try meeting(params.id)
        let title = params.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw ControlError(.invalidValue, "Give a title.")
        }
        var saveError: Error?
        meetings.textSaves.save(.title, of: record.id) { [meetings] in
            do {
                try await meetings.rename(record.id, to: title)
            } catch {
                saveError = error
                throw error
            }
        }
        await meetings.textSaves.finish(record.id)
        if saveError != nil {
            throw ControlError(.saveFailed, "Suniye could not save the new title.")
        }
        return MeetingResult(meeting: Self.item(currentRecord(record.id) ?? record))
    }

    func appendNotes(_ params: NotesAppendParams) async throws -> NotesAppendResult {
        let record = try meeting(params.id)
        guard !params.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ControlError(.invalidValue, "Give the text to add.")
        }
        do {
            let notes = try await meetings.notesDrafts.append(params.text, to: record.id).after
            return NotesAppendResult(id: Self.idText(record.id), notesCharacters: notes.count)
        } catch MeetingNotesError.unreadable {
            throw ControlError(.unreadable, "The notes of this meeting cannot be read, so Suniye did not write over them.")
        } catch {
            throw ControlError(.saveFailed, "Suniye could not save the notes.")
        }
    }

    // MARK: - Helpers

    private func meeting(_ text: String) throws -> MeetingRecord {
        try Self.resolve(text, in: meetings.recordedMeetings, newestWord: "latest", noun: "meeting", id: \.id)
    }

    /// The record of a meeting that records lives in its session.
    private func currentRecord(_ id: UUID) -> MeetingRecord? {
        if let live = meetings.live, live.id == id {
            return live.record
        }
        return meetings.record(id)
    }

    /// The notes with the text typed on an open page: the draft when there
    /// is one, else the file.
    private func notesNow(of id: UUID) async throws -> String {
        if let draft = meetings.notesDrafts.texts[id] {
            return draft
        }
        do {
            return try await meetings.notes(of: id)
        } catch {
            throw ControlError(.unreadable, "The notes of this meeting cannot be read.")
        }
    }

    private func summaryNow(of id: UUID) async throws -> String? {
        do {
            return try await meetings.summary(of: id)
        } catch {
            throw ControlError(.unreadable, "The summary of this meeting cannot be read.")
        }
    }

    private func transcriptNow(of id: UUID) async throws -> [MeetingSegment] {
        do {
            return try await meetings.transcript(of: id)
        } catch {
            throw ControlError(.unreadable, "The transcript of this meeting cannot be read.")
        }
    }

    static func item(_ record: MeetingRecord) -> MeetingItem {
        MeetingItem(
            id: idText(record.id),
            title: record.title,
            startedAt: record.startedAt,
            endedAt: record.endedAt,
            durationSeconds: record.meetingLength.map { Int($0.rounded()) },
            status: kebabCase(record.status.rawValue),
            callApp: record.callAppName,
            hasSummary: record.status == .done
        )
    }

    /// The lines as the meeting page shows them, with times on the page's
    /// clock: from the meeting start, paused time included. `fromMs` and
    /// `toMs` keep the lines that start in `fromMs..<toMs`.
    static func lines(of record: MeetingRecord, segments: [MeetingSegment], fromMs: Int?, toMs: Int?) -> [TranscriptLine] {
        let timeline = MeetingTimeline(pauses: record.pauses)
        return segments.compactMap { segment in
            let start = milliseconds(timeline.wallSeconds(forSample: segment.audioStart))
            if let fromMs, start < fromMs { return nil }
            if let toMs, start >= toMs { return nil }
            return TranscriptLine(
                time: MeetingTranscript.clock(Double(start) / 1000),
                startMs: start,
                endMs: milliseconds(timeline.wallSeconds(forSample: segment.audioEnd)),
                speaker: record.speakerLabels?.label(segment),
                text: segment.text
            )
        }
    }

    static func limit(_ value: Int?) throws -> Int {
        let limit = value ?? ListParams.defaultLimit
        guard limit >= 1 else {
            throw ControlError(.invalidValue, "The limit must be 1 or more.")
        }
        return limit
    }

    private static func milliseconds(_ seconds: Double) -> Int {
        Int((seconds * 1000).rounded(.down))
    }
}
