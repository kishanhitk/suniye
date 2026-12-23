import XCTest
@testable import Suniye

/// Opt-in driver: asks the questions of SUNIYE_LIBRARY_EVAL_SET across its
/// meetings, with the model of SUNIYE_SUMMARY_EVAL_MODEL, through the app's
/// MeetingIndex, MeetingStore and MeetingLibraryWriter. Each meeting gets its
/// event's attendees, the saved summary of that model, and the segments of
/// `<set folder>/../conversations/<name>.json`. It writes
/// `<SUNIYE_SUMMARY_EVAL_OUT>/library-<model>.json` with the checked answers,
/// and `swift.<model>.json` with each question's prompt, reply and meeting
/// numbers in the rows of the lab (library_lab.py), so the lab's check can
/// read them too. With SUNIYE_LIBRARY_EVAL_WORDS, a lab result file, each
/// question uses the search words of that run.
final class MeetingLibraryCallsEvalTests: XCTestCase {
    private struct Segment: Decodable {
        let track: MeetingTrack
        let audioStart: Int
        let text: String
    }

    private struct Attendee: Decodable {
        let name: String
        let email: String
        let isMe: Bool
    }

    private struct EvalSet: Decodable {
        struct Meeting: Decodable {
            let name: String
            let title: String
            let startedAt: Date
            let seconds: Double
            let attendees: [Attendee]
            let summaries: [String: String]
        }

        struct Question: Decodable {
            let id: String
            let text: String
        }

        let now: Date
        let timeZone: String
        let meetings: [Meeting]
        let questions: [Question]
    }

    private struct Conversation: Decodable {
        let segments: [Segment]
    }

    private struct Sentence: Encodable {
        let text: String
        let outcome: String
        let meeting: String?
        let time: String?
        let source: String?
    }

    private struct Answer: Encodable {
        let question: String
        let answer: String?
        let error: String?
        let read: [String]
        let seconds: Double
        let sentences: [Sentence]
    }

    private struct Run: Encodable {
        let model: String
        let answers: [Answer]
    }

    /// A row of the lab: the prompt, the reply and the meeting of each
    /// number.
    private struct Row: Encodable {
        let id: String
        let design = "swift"
        let searchWords: String?
        let prompt: String?
        let reply: String
        /// The reply to the first of two answer requests.
        let firstReply: String?
        let numbered: [String: String]
        let fixed: Bool
        let seconds: Double
    }

    private static let environment = ProcessInfo.processInfo.environment

    func testAskAcrossCalls() async throws {
        guard let setPath = Self.environment["SUNIYE_LIBRARY_EVAL_SET"], !setPath.isEmpty,
              let output = Self.environment["SUNIYE_SUMMARY_EVAL_OUT"], !output.isEmpty,
              let modelName = Self.environment["SUNIYE_SUMMARY_EVAL_MODEL"], !modelName.isEmpty else {
            throw XCTSkip("Set SUNIYE_LIBRARY_EVAL_SET, SUNIYE_SUMMARY_EVAL_OUT and SUNIYE_SUMMARY_EVAL_MODEL")
        }
        let outputURL = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let setURL = URL(fileURLWithPath: setPath)
        let set = try decoder.decode(EvalSet.self, from: Data(contentsOf: setURL))
        let conversations = setURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("conversations", isDirectory: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: set.timeZone))
        calendar.firstWeekday = 2

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingLibraryCallsEval-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let index = MeetingIndex(fileURL: folder.appendingPathComponent("meetings-index.sqlite"))
        let store = MeetingStore(rootDirectory: folder.appendingPathComponent("meetings", isDirectory: true))
        var meetings: [MeetingLibraryMeeting] = []
        var nameOf: [UUID: String] = [:]
        for meeting in set.meetings {
            var record = MeetingRecord(title: meeting.title, startedAt: meeting.startedAt, tracks: [.you, .them], status: .done, templateID: "general")
            record.endedAt = meeting.startedAt.addingTimeInterval(meeting.seconds)
            record.event = MeetingEvent(
                id: MeetingEventID(identifier: meeting.name, start: meeting.startedAt),
                seriesID: nil,
                calendarID: "eval",
                title: meeting.title,
                end: meeting.startedAt.addingTimeInterval(meeting.seconds),
                isAllDay: false,
                isDeclined: false,
                attendees: meeting.attendees.map { MeetingAttendee(name: $0.name, email: $0.email, isMe: $0.isMe) },
                location: nil,
                callLink: nil
            )
            try await store.create(record)
            if let summary = meeting.summaries[modelName] {
                try await store.saveSummary(summary, for: record.id)
            }
            let library = MeetingLibraryMeeting(record, me: [])
            let segments = try decoder.decode(Conversation.self, from: Data(contentsOf: conversations.appendingPathComponent("\(meeting.name).json"))).segments
            let lines = segments.sorted { $0.audioStart < $1.audioStart }.enumerated().map { position, segment in
                MeetingIndexLine(
                    meetingID: library.id,
                    position: position,
                    segmentID: UUID(),
                    track: segment.track,
                    audioStart: segment.audioStart,
                    seconds: segment.audioStart / MeetingAudioFormat.sampleRate,
                    text: segment.text,
                    speaker: nil
                )
            }
            await index.replace(library.id, lines: lines)
            meetings.append(library)
            nameOf[library.id] = meeting.name
        }

        var labWords: [String: String] = [:]
        if let path = Self.environment["SUNIYE_LIBRARY_EVAL_WORDS"], !path.isEmpty {
            struct LabRow: Decodable {
                let id: String
                let searchWords: String?
            }
            for row in try JSONDecoder().decode([LabRow].self, from: Data(contentsOf: URL(fileURLWithPath: path))) {
                labWords[row.id] = row.searchWords
            }
        }
        let only = Self.environment["SUNIYE_LIBRARY_EVAL_ONLY"].map { Set($0.split(separator: ",").map(String.init)) } ?? []
        let (appModel, stop) = try MeetingEvalModel.named(modelName)
        _ = await appModel.tokenCount("Warm up.")
        let model = MeetingEvalRecordingModel(model: appModel)
        let writer = MeetingLibraryWriter(model: model, index: index, store: store)
        var answers: [Answer] = []
        var rows: [Row] = []
        for question in set.questions where only.isEmpty || only.contains(question.id) {
            await model.clear()
            await model.setSearchWords(labWords[question.id])
            let started = ContinuousClock.now
            let dates = MeetingDateWords(in: question.text, now: set.now, calendar: calendar)
            if let dates, MeetingQuestionScope.limits(question.text, to: dates, tagger: MeetingTerms.tagger()), !meetings.contains(where: { dates.holds($0.startedAt) }) {
                let text = MeetingLibraryPrompt.noMeetings(from: dates.phrase)
                answers.append(Answer(question: question.id, answer: text, error: nil, read: [], seconds: 0, sentences: []))
                rows.append(Row(id: question.id, searchWords: nil, prompt: nil, reply: text, firstReply: nil, numbered: [:], fixed: true, seconds: 0))
                continue
            }
            let result: MeetingLibraryResult
            do {
                result = try await writer.answer(.question(question.text), meetings: meetings, indexWrite: 0, now: set.now, calendar: calendar, namesAttendees: true) { _ in true }
            } catch {
                // A failed Ask has no lab row; its error is in the answers file.
                answers.append(Answer(question: question.id, answer: nil, error: String(describing: error), read: [], seconds: (ContinuousClock.now - started) / .seconds(1), sentences: []))
                continue
            }
            let seconds = (ContinuousClock.now - started) / .seconds(1)
            let checked = result.result.answer
            let shown = checked.sentences.isEmpty ? MeetingLibraryPrompt.notSaid : checked.text { "(\(nameOf[$0.meetingID] ?? "?") \($0.label))" }
            answers.append(Answer(
                question: question.id,
                answer: shown,
                error: nil,
                read: result.read.compactMap { nameOf[$0] }.sorted(),
                seconds: seconds,
                sentences: result.result.sentences.map { sentence in
                    let target = sentence.cite.map(MeetingAnswer.Sentence.Target.line) ?? sentence.summaryOf.map(MeetingAnswer.Sentence.Target.summary)
                    return Sentence(
                        text: sentence.text,
                        outcome: sentence.outcome.logName,
                        meeting: target.flatMap { nameOf[$0.meetingID] },
                        time: target.map(\.label),
                        source: sentence.cite.flatMap { result.lines[$0.line] }
                    )
                }
            ))
            let calls = await model.calls
            let search = calls.first { $0.request.kind == .searchWords }?.reply
            let answerCalls = calls.filter { $0.request.kind == .answer }
            if let answer = answerCalls.last {
                let numbered = Dictionary(uniqueKeysWithValues: result.numbered.enumerated().map { (String($0.offset + 1), nameOf[$0.element] ?? "?") })
                let first = answerCalls.count > 1 ? answerCalls[0].reply : nil
                rows.append(Row(id: question.id, searchWords: search, prompt: answer.request.text, reply: answer.reply ?? "", firstReply: first, numbered: numbered, fixed: false, seconds: seconds))
            } else {
                // No model answered: the row holds the app's own answer.
                rows.append(Row(id: question.id, searchWords: search, prompt: nil, reply: shown, firstReply: nil, numbered: [:], fixed: true, seconds: seconds))
            }
        }
        await stop()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(Run(model: modelName, answers: answers)).write(to: outputURL.appendingPathComponent("library-\(modelName).json"))
        try encoder.encode(rows).write(to: outputURL.appendingPathComponent("swift.\(modelName).json"))
    }
}
