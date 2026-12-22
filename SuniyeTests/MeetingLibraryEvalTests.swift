import XCTest
@testable import Suniye

/// Opt-in driver for the Ask your meetings part of `evals/meeting-summary`.
/// It skips unless its folders are set; evals/README.md has the full run.
///
/// It indexes the meetings of SUNIYE_ASK_EVAL_MEETINGS (default A-45,B-45)
/// from SUNIYE_SUMMARY_EVAL_DIR (the Ask meetings) together with the two
/// meetings of `meetings-library/dates.json`, asks every question of all of
/// them across all of them with the model of SUNIYE_SUMMARY_EVAL_MODEL,
/// through the app's MeetingIndex and MeetingLibraryWriter, and writes
/// `<SUNIYE_SUMMARY_EVAL_OUT>/library-<model>.json`. "Today" is noon on the
/// 15th of this month: A-45 is dated in the last month, B-45 and D-this
/// today, D-last in the last month.
final class MeetingLibraryEvalTests: XCTestCase {
    private struct Segment: Decodable {
        let track: MeetingTrack
        let audioStart: Int
        let text: String
    }

    private struct AskMeeting: Decodable {
        struct Question: Decodable {
            let id: String
            let text: String
        }

        let name: String
        let questions: [Question]
        let segments: [Segment]
    }

    private struct Dates: Decodable {
        struct Meeting: Decodable {
            let name: String
            let title: String
            /// Months before this one.
            let month: Int
            let segments: [Segment]
        }

        struct Question: Decodable {
            let id: String
            let text: String
        }

        let meetings: [Meeting]
        let questions: [Question]
    }

    private struct Sentence: Encodable {
        let text: String
        let outcome: String
        /// The name of the cited meeting.
        let meeting: String?
        let cite: String?
        /// The start, in samples, of the cited line.
        let citeStart: Int?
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
        let meetings: [String: String]
        let answers: [Answer]
    }

    private struct EvalError: Error, CustomStringConvertible {
        let description: String
    }

    private static let environment = ProcessInfo.processInfo.environment

    func testAskAcrossMeetings() async throws {
        guard let directory = Self.environment["SUNIYE_SUMMARY_EVAL_DIR"], !directory.isEmpty,
              let output = Self.environment["SUNIYE_SUMMARY_EVAL_OUT"], !output.isEmpty,
              let modelName = Self.environment["SUNIYE_SUMMARY_EVAL_MODEL"], !modelName.isEmpty else {
            throw XCTSkip("Set SUNIYE_SUMMARY_EVAL_DIR, SUNIYE_SUMMARY_EVAL_OUT and SUNIYE_SUMMARY_EVAL_MODEL")
        }
        let outputURL = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        let names = (Self.environment["SUNIYE_ASK_EVAL_MEETINGS"].flatMap { $0.isEmpty ? nil : $0 } ?? "A-45,B-45").split(separator: ",").map(String.init)
        let askMeetings = try names.map { try JSONDecoder().decode(AskMeeting.self, from: Data(contentsOf: folder.appendingPathComponent("\($0).json"))) }
        let dates = try JSONDecoder().decode(Dates.self, from: Data(contentsOf: folder.deletingLastPathComponent().appendingPathComponent("meetings-library/dates.json")))

        let calendar = Calendar.current
        let monthStart = try XCTUnwrap(calendar.dateInterval(of: .month, for: Date())).start
        let now = try XCTUnwrap(calendar.date(byAdding: DateComponents(day: 14, hour: 12), to: monthStart))
        let lastMonth = try XCTUnwrap(calendar.dateInterval(of: .month, for: try XCTUnwrap(calendar.date(byAdding: .month, value: -1, to: now)))).start
        var records: [(name: String, meeting: MeetingLibraryMeeting, segments: [Segment])] = []
        for (index, meeting) in askMeetings.enumerated() {
            let startedAt = index == 0 ? lastMonth.addingTimeInterval(5 * 86_400) : now.addingTimeInterval(-7_200)
            records.append((meeting.name, Self.meeting(title: "Planning sync", startedAt: startedAt), meeting.segments))
        }
        for meeting in dates.meetings {
            let startedAt = meeting.month == 0 ? now.addingTimeInterval(-3_600) : lastMonth.addingTimeInterval(12 * 86_400)
            records.append((meeting.name, Self.meeting(title: meeting.title, startedAt: startedAt), meeting.segments))
        }

        let indexFolder = outputURL.appendingPathComponent("library-index-\(modelName)", isDirectory: true)
        try? FileManager.default.removeItem(at: indexFolder)
        try FileManager.default.createDirectory(at: indexFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: indexFolder) }
        let index = MeetingIndex(fileURL: indexFolder.appendingPathComponent("meetings-index.sqlite"))
        for record in records {
            let lines = record.segments.sorted { $0.audioStart < $1.audioStart }.enumerated().map { position, segment in
                MeetingIndexLine(
                    meetingID: record.meeting.id,
                    position: position,
                    segmentID: UUID(),
                    track: segment.track,
                    audioStart: segment.audioStart,
                    seconds: segment.audioStart / MeetingAudioFormat.sampleRate,
                    text: segment.text,
                    speaker: nil
                )
            }
            await index.replace(record.meeting.id, lines: lines)
        }
        let nameOf = Dictionary(uniqueKeysWithValues: records.map { ($0.meeting.id, $0.name) })

        let questions = askMeetings.flatMap { meeting in meeting.questions.filter { !$0.id.hasPrefix("notes-") }.map { (id: "\(meeting.name)/\($0.id)", text: $0.text) } }
            + dates.questions.map { (id: $0.id, text: $0.text) }
        let (appModel, stop) = try MeetingEvalModel.named(modelName)
        _ = await appModel.tokenCount("Warm up.")
        let store = MeetingStore(rootDirectory: indexFolder.appendingPathComponent("meetings", isDirectory: true))
        let writer = MeetingLibraryWriter(model: appModel, index: index, store: store)
        var answers: [Answer] = []
        for question in questions {
            let started = ContinuousClock.now
            do {
                let result = try await writer.answer(.question(question.text), meetings: records.map(\.meeting), indexWrite: 0, now: now, namesAttendees: true) { _ in true }
                let answer = result.result.answer
                answers.append(Answer(
                    question: question.id,
                    answer: answer.sentences.isEmpty ? MeetingLibraryPrompt.notSaid : answer.text { "(\(nameOf[$0.meetingID] ?? "?") \($0.label))" },
                    error: nil,
                    read: result.read.compactMap { nameOf[$0] }.sorted(),
                    seconds: (ContinuousClock.now - started) / .seconds(1),
                    sentences: result.result.sentences.map { sentence in
                        let cite = sentence.cite
                        return Sentence(text: sentence.text, outcome: sentence.outcome.logName, meeting: cite.flatMap { nameOf[$0.meetingID] }, cite: cite?.time, citeStart: cite?.audioStart)
                    }
                ))
            } catch {
                answers.append(Answer(question: question.id, answer: nil, error: String(describing: error), read: [], seconds: (ContinuousClock.now - started) / .seconds(1), sentences: []))
            }
        }
        await stop()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let run = Run(model: modelName, meetings: Dictionary(uniqueKeysWithValues: records.map { ($0.name, $0.meeting.startedAt.formatted(.iso8601)) }), answers: answers)
        try encoder.encode(run).write(to: outputURL.appendingPathComponent("library-\(modelName).json"))
    }

    private static func meeting(title: String, startedAt: Date) -> MeetingLibraryMeeting {
        var record = MeetingRecord(title: title, startedAt: startedAt, tracks: [.you, .them], status: .done, templateID: "general")
        record.endedAt = startedAt.addingTimeInterval(2_700)
        return MeetingLibraryMeeting(record, me: [])
    }
}
