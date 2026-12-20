import Darwin
import SuniyeAnalytics
import SuniyeControl
import XCTest
@testable import Suniye

/// The suniye command line tool against the app: the socket server and its
/// router run in the flow app, on a temporary socket, and requests come from
/// the real tool or from its client off the main actor, as the tool sends them.
@MainActor
final class CommandLineFlowTests: XCTestCase {
    private let wall = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Access and analytics

    func testTheSwitchDecidesWhatTheCommandLineReads() async throws {
        let app = try FlowApp(self)
        try await seedMeeting(in: app, title: "Design sync", startedAt: wall.addingTimeInterval(-7_200))
        try await seedMeeting(in: app, title: "Release plan", startedAt: wall.addingTimeInterval(-3_600))
        await app.launch()
        let socket = try serve(app)

        let status = try await call(.appStatus, EmptyParams(), as: StatusResult.self, socket)
        XCTAssertFalse(status.commandLineAccess, "access is off by default")
        let refused = try await failure(.meetingsList, ListParams(), socket)
        XCTAssertEqual(refused.code, .accessOff)

        app.appState.commandLineAccessEnabled = true
        let list = try await call(.meetingsList, ListParams(), as: MeetingsListResult.self, socket)
        XCTAssertEqual(list.meetings.map(\.title), ["Release plan", "Design sync"], "newest first")

        let unknown = try await raw(#"{"jsonrpc":"2.0","id":7,"protocol":1,"method":"pat@example.com","params":{}}"#, socket)
        XCTAssertEqual(unknown, .failure(ControlError(.unknownMethod, "This Suniye has no such method.")))
        let broken = try await raw("not json", socket)
        XCTAssertEqual(try? broken.get(), nil)

        let events = app.analytics.trackedEvents.filter { $0.name == "cli_request" }.map(\.props)
        XCTAssertEqual(events, [
            ["kind": .label(SafeLabel("app.status")), "outcome": .label(SafeLabel("ok"))],
            ["kind": .label(SafeLabel("meetings.list")), "outcome": .label(SafeLabel("access_off"))],
            ["kind": .label(SafeLabel("meetings.list")), "outcome": .label(SafeLabel("ok"))],
            ["kind": .label(SafeLabel("unknown")), "outcome": .label(SafeLabel("unknown_method"))],
            ["kind": .label(SafeLabel("invalid_request")), "outcome": .label(SafeLabel("invalid_request"))],
        ], "fixed labels only: no method name or text that a caller sent")
    }

    // MARK: - The tool

    func testTheToolPrintsWhatTheMeetingPageShows() async throws {
        let app = try FlowApp(self, general: accessOn())
        // Paused from 0:10 to 0:30 on the wall clock: audio second 15 is wall second 35.
        let record = try await seedMeeting(
            in: app,
            title: "Design sync",
            startedAt: wall.addingTimeInterval(-3_600),
            pauses: [MeetingPause(start: 10, end: 30)],
            lines: [(.you, 2, 4, "Shall we start?"), (.them, 15, 18, "The release moves to Friday."), (.you, 40, 42, "Agreed.")],
            notes: "Ask about the release.",
            summary: "## Overview\nThe release moves to Friday."
        )
        await app.launch()
        let socket = try serve(app)

        let list = try await runTool(["meetings", "list", "--json", "--no-launch"], socket: socket)
        XCTAssertEqual(list.status, 0, list.errors)
        let listed = try ControlProtocol.makeDecoder().decode(MeetingsListResult.self, from: Data(list.output.utf8))
        XCTAssertEqual(listed.meetings.map(\.id), [record.id.uuidString.lowercased()])

        let all = try await runTool(["meetings", "show", String(record.id.uuidString.prefix(8)), "--part", "all", "--no-launch"], socket: socket)
        XCTAssertEqual(all.status, 0, all.errors)
        let segments = try await app.appState.meetings.transcript(of: record.id)
        let expected = MeetingExport.markdown(
            record: try XCTUnwrap(app.appState.meetings.record(record.id)),
            summary: "## Overview\nThe release moves to Friday.",
            notes: "Ask about the release.",
            segments: segments
        )
        XCTAssertEqual(all.output, expected + "\n", "the same Markdown as Export as Markdown")

        let range = try await runTool(["meetings", "show", "latest", "--part", "transcript", "--from", "00:35", "--json", "--no-launch"], socket: socket)
        XCTAssertEqual(range.status, 0, range.errors)
        let shown = try ControlProtocol.makeDecoder().decode(MeetingShowResult.self, from: Data(range.output.utf8))
        XCTAssertEqual(shown.lines?.map(\.text), ["The release moves to Friday.", "Agreed."])
        XCTAssertEqual(shown.lines?.first?.time, "00:35", "times on the page's clock, paused time included")
        XCTAssertEqual(shown.lines?.first?.startMs, 35_000)
        XCTAssertEqual(shown.lines?.first?.speaker, "Them")

        let wrong = try await runTool(["meetings", "show", "latest", "--part", "summary", "--from", "1:00", "--no-launch"], socket: socket)
        XCTAssertEqual(wrong.status, 2, "wrong usage")
        let short = try await runTool(["meetings", "show", "abc", "--json", "--no-launch"], socket: socket)
        XCTAssertEqual(short.status, 1)
        XCTAssertTrue(short.output.contains("\"invalid_value\""), short.output)
    }

    func testTheToolPrintsTheSpeakersOfAnImportedTranscript() async throws {
        let app = try FlowApp(self, general: accessOn())
        let file = app.root.appendingPathComponent("review.srt")
        try Data("""
        1
        00:00:05,000 --> 00:00:08,000
        Priya Shah: We ship on Thursday.

        2
        00:00:08,000 --> 00:00:10,000
        Yes. The plan: notes go out when x < 5 and y > 2.

        3
        00:00:12,500 --> 00:00:14,000
        Dr. Arjun Rao: Fine.
        """.utf8).write(to: file)
        await app.launch()
        let meetings = app.appState.meetings
        meetings.importFile(file)
        await waitUntil { meetings.meetings.count == 1 }
        let id = try XCTUnwrap(meetings.meetings.first?.id)
        let socket = try serve(app)

        let json = try await runTool(["meetings", "show", "latest", "--part", "transcript", "--json", "--no-launch"], socket: socket)
        XCTAssertEqual(json.status, 0, json.errors)
        let shown = try ControlProtocol.makeDecoder().decode(MeetingShowResult.self, from: Data(json.output.utf8))
        XCTAssertEqual(shown.id, id.uuidString.lowercased())
        XCTAssertEqual(shown.lines?.map(\.speaker), ["Priya Shah", "Priya Shah", "Dr. Arjun Rao"], "a cue with no name keeps the name of the cue before it")
        XCTAssertEqual(shown.lines?.map(\.startMs), [5_000, 8_000, 12_500])
        XCTAssertEqual(shown.lines?.map(\.endMs), [8_000, 10_000, 14_000])

        let plain = try await runTool(["meetings", "show", "latest", "--part", "transcript", "--no-launch"], socket: socket)
        XCTAssertEqual(plain.status, 0, plain.errors)
        XCTAssertEqual(plain.output, """
        [00:05] Priya Shah: We ship on Thursday.
        [00:08] Priya Shah: Yes. The plan: notes go out when x < 5 and y > 2.
        [00:12] Dr. Arjun Rao: Fine.

        """)
    }

    func testAnIDStartThatFitsTwoMeetingsNamesBoth() async throws {
        let app = try FlowApp(self, general: accessOn())
        let first = try XCTUnwrap(UUID(uuidString: "abcd1111-0000-4000-8000-000000000001"))
        let second = try XCTUnwrap(UUID(uuidString: "abcd2222-0000-4000-8000-000000000002"))
        try await seedMeeting(in: app, id: first, title: "One", startedAt: wall.addingTimeInterval(-7_200))
        try await seedMeeting(in: app, id: second, title: "Two", startedAt: wall.addingTimeInterval(-3_600))
        await app.launch()
        let socket = try serve(app)

        let error = try await failure(.meetingsShow, MeetingShowParams(id: "ABCD", part: .summary), socket)
        XCTAssertEqual(error.code, .ambiguousID)
        XCTAssertEqual(Set(error.matches ?? []), [first.uuidString.lowercased(), second.uuidString.lowercased()])
        let one = try await call(.meetingsShow, MeetingShowParams(id: "abcd1", part: .summary), as: MeetingShowResult.self, socket)
        XCTAssertEqual(one.title, "One")
    }

    func testRenameShowsOnTheRecordAtOnce() async throws {
        let app = try FlowApp(self, general: accessOn())
        let record = try await seedMeeting(in: app, title: "Untitled meeting", startedAt: wall)
        await app.launch()
        let socket = try serve(app)

        let renamed = try await call(.meetingsRename, MeetingRenameParams(id: "latest", title: "  Pricing review "), as: MeetingResult.self, socket)

        XCTAssertEqual(renamed.meeting.title, "Pricing review")
        XCTAssertEqual(app.appState.meetings.record(record.id)?.title, "Pricing review")
        let stored = await store(app).record(record.id)
        XCTAssertEqual(stored?.title, "Pricing review")
        XCTAssertEqual(stored?.titleSource, .user)
    }

    // MARK: - Notes

    func testTwoAppendsAtOnceBothReachTheNotes() async throws {
        let app = try FlowApp(self, general: accessOn())
        let record = try await seedMeeting(in: app, title: "Sync", startedAt: wall, notes: "Agenda")
        await app.launch()
        let socket = try serve(app)

        async let first = call(.meetingsNotesAppend, NotesAppendParams(id: "latest", text: "Ship on Friday."), as: NotesAppendResult.self, socket)
        async let second = call(.meetingsNotesAppend, NotesAppendParams(id: "latest", text: "Kishan owns the notes."), as: NotesAppendResult.self, socket)
        _ = try await (first, second)

        let notes = try await store(app).savedNotes(of: record.id)
        XCTAssertTrue(notes.hasPrefix("Agenda\n\n"), notes)
        XCTAssertTrue(notes.contains("Ship on Friday."), notes)
        XCTAssertTrue(notes.contains("Kishan owns the notes."), notes)
    }

    func testAnAppendKeepsTheTextTypedOnTheOpenPage() async throws {
        let app = try FlowApp(self, general: accessOn())
        let record = try await seedMeeting(in: app, title: "Sync", startedAt: wall, notes: "A")
        await app.launch()
        let socket = try serve(app)
        let meetings = app.appState.meetings
        let opened = await meetings.notesDrafts.open(record.id)
        XCTAssertEqual(opened, "A")

        // Typed on the page and not saved yet: a save waits for a pause in the typing.
        meetings.notesDrafts.edit(record.id, markdown: "AB", base: "A", ended: false)
        _ = try await call(.meetingsNotesAppend, NotesAppendParams(id: "latest", text: "X"), as: NotesAppendResult.self, socket)

        XCTAssertEqual(meetings.notesDrafts.texts[record.id], "AB\n\nX", "the page shows the added text")
        let saved = try await store(app).savedNotes(of: record.id)
        XCTAssertEqual(saved, "AB\n\nX")

        // A keystroke that reached the editor before it showed X.
        meetings.notesDrafts.edit(record.id, markdown: "ABC", base: "AB", ended: true)
        meetings.notesDrafts.close(record.id)
        await meetings.textSaves.finish(record.id)
        let final = try await store(app).savedNotes(of: record.id)
        XCTAssertEqual(final, "ABC\n\nX")
    }

    func testAPageThatOpensTypesAndClosesDuringAnAppendKeepsBothTexts() async throws {
        let app = try FlowApp(self, general: accessOn())
        let record = try await seedMeeting(in: app, title: "Sync", startedAt: wall, notes: "A")
        await app.launch()
        let meetings = app.appState.meetings

        let append = Task { try await meetings.notesDrafts.append("X", to: record.id) }
        await Task.yield()
        let opened = await meetings.notesDrafts.open(record.id)
        let typed = try XCTUnwrap(opened)
        meetings.notesDrafts.edit(record.id, markdown: typed + "B", base: typed, ended: true)
        meetings.notesDrafts.close(record.id)
        _ = try await append.value
        await meetings.textSaves.finish(record.id)

        let notes = try await store(app).savedNotes(of: record.id)
        XCTAssertTrue(notes.contains("B"), notes)
        XCTAssertTrue(notes.contains("X"), notes)
    }

    func testUnreadableNotesStayAsTheyAre() async throws {
        let app = try FlowApp(self, general: accessOn())
        let record = try await seedMeeting(in: app, title: "Sync", startedAt: wall, notes: "Private")
        await app.launch()
        let socket = try serve(app)
        let notesFile = store(app).folder(for: record.id).appendingPathComponent("notes.txt")
        XCTAssertEqual(chmod(notesFile.path, 0o000), 0)
        addTeardownBlock { _ = chmod(notesFile.path, 0o600) }

        let error = try await failure(.meetingsNotesAppend, NotesAppendParams(id: "latest", text: "X"), socket)

        XCTAssertEqual(error.code, .unreadable)
        _ = chmod(notesFile.path, 0o600)
        XCTAssertEqual(try String(contentsOf: notesFile, encoding: .utf8), "Private")
    }

    func testAnUnreadableTranscriptIsAnErrorAndNotAnEmptyTranscript() async throws {
        let app = try FlowApp(self, general: accessOn())
        let record = try await seedMeeting(in: app, title: "Sync", startedAt: wall, lines: [(.you, 1, 3, "We ship on Friday.")])
        await app.launch()
        let socket = try serve(app)
        let file = store(app).folder(for: record.id).appendingPathComponent("segments.jsonl")
        XCTAssertEqual(chmod(file.path, 0o200), 0)
        addTeardownBlock { _ = chmod(file.path, 0o600) }

        let transcript = try await failure(.meetingsShow, MeetingShowParams(id: "latest", part: .transcript), socket)
        let all = try await failure(.meetingsShow, MeetingShowParams(id: "latest", part: .all), socket)

        XCTAssertEqual(transcript.code, .unreadable)
        XCTAssertEqual(all.code, .unreadable)
    }

    func testKeepTranscriptsFromTheCommandLineWaitsForACheckAndThenShowSaysTheTranscriptWasDeleted() async throws {
        let app = try FlowApp(self, general: accessOn())
        let record = try await seedMeeting(
            in: app,
            title: "Sync",
            startedAt: Date().addingTimeInterval(-40 * 24 * 60 * 60),
            lines: [(.you, 1, 3, "We ship on Friday.")],
            summary: "## Overview\nShip Friday."
        )
        await app.launch()
        let socket = try serve(app)

        _ = try await call(.settingsSet, SettingSetParams(key: "keep-transcripts", value: "thirty-days"), as: SettingValueResult.self, socket)
        let saved = app.appState.meetings.settings.transcriptRetention
        let kept = try await call(.meetingsShow, MeetingShowParams(id: record.id.uuidString, part: .transcript), as: MeetingShowResult.self, socket)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("hello.srt")
        try Data("1\n00:00:01,000 --> 00:00:03,000\nHello there.\n".utf8).write(to: file)
        app.appState.meetings.importFile(file)
        await waitUntil(timeout: 10) { app.appState.meetings.record(record.id)?.transcriptDeletedAt != nil }
        let transcript = try await failure(.meetingsShow, MeetingShowParams(id: record.id.uuidString, part: .transcript), socket)
        let all = try await call(.meetingsShow, MeetingShowParams(id: record.id.uuidString, part: .all), as: MeetingShowResult.self, socket)

        XCTAssertEqual(saved, .thirtyDays)
        XCTAssertEqual(kept.lines?.map(\.text), ["We ship on Friday."], "a change from the command line deletes nothing until a check: here the check after an import")
        XCTAssertEqual(transcript.code, .notFound)
        XCTAssertEqual(transcript.message, "The transcript of this meeting was deleted.")
        XCTAssertEqual(all.markdown?.contains("Ship Friday."), true)
        XCTAssertEqual(all.markdown?.contains("## Transcript"), false)
    }

    func testAnUnreadableSummaryOrNotesIsAnErrorAndNotEmptyText() async throws {
        let app = try FlowApp(self, general: accessOn())
        let record = try await seedMeeting(in: app, title: "Sync", startedAt: wall, notes: "Private", summary: "## Decisions\n- Ship on Friday")
        await app.launch()
        let socket = try serve(app)
        let folder = store(app).folder(for: record.id)
        let summaryFile = folder.appendingPathComponent("summary.md")
        let notesFile = folder.appendingPathComponent("notes.txt")
        addTeardownBlock {
            _ = chmod(summaryFile.path, 0o600)
            _ = chmod(notesFile.path, 0o600)
        }

        XCTAssertEqual(chmod(summaryFile.path, 0o200), 0)
        let summary = try await failure(.meetingsShow, MeetingShowParams(id: "latest", part: .summary), socket)
        let summaryInAll = try await failure(.meetingsShow, MeetingShowParams(id: "latest", part: .all), socket)
        XCTAssertEqual(chmod(summaryFile.path, 0o600), 0)
        XCTAssertEqual(chmod(notesFile.path, 0o200), 0)
        let notesInAll = try await failure(.meetingsShow, MeetingShowParams(id: "latest", part: .all), socket)

        XCTAssertEqual(summary, ControlError(.unreadable, "The summary of this meeting cannot be read."))
        XCTAssertEqual(summaryInAll, ControlError(.unreadable, "The summary of this meeting cannot be read."))
        XCTAssertEqual(notesInAll, ControlError(.unreadable, "The notes of this meeting cannot be read."))
    }

    func testAMeetingFolderThatCannotBeSearchedIsUnreadable() async throws {
        let app = try FlowApp(self, general: accessOn())
        let record = try await seedMeeting(in: app, title: "Sync", startedAt: wall, notes: "Private", summary: "## Decisions\n- Ship on Friday")
        await app.launch()
        let socket = try serve(app)
        let folder = store(app).folder(for: record.id)
        addTeardownBlock { _ = chmod(folder.path, 0o755) }
        XCTAssertEqual(chmod(folder.path, 0o600), 0)

        let summary = try await failure(.meetingsShow, MeetingShowParams(id: "latest", part: .summary), socket)
        let notes = try await failure(.meetingsShow, MeetingShowParams(id: "latest", part: .notes), socket)

        XCTAssertEqual(summary.code, .unreadable)
        XCTAssertEqual(notes.code, .unreadable)
    }

    func testExportOfAnUnreadableSummaryOrNotesFailsAndWritesNoFile() async throws {
        let app = try FlowApp(self, general: accessOn())
        let record = try await seedMeeting(in: app, title: "Sync", startedAt: wall, notes: "Private", summary: "## Decisions\n- Ship on Friday")
        await app.launch()
        let folder = store(app).folder(for: record.id)
        let exported = app.root.appendingPathComponent("Sync.md")
        addTeardownBlock {
            _ = chmod(folder.appendingPathComponent("summary.md").path, 0o600)
            _ = chmod(folder.appendingPathComponent("notes.txt").path, 0o600)
        }

        for name in ["summary.md", "notes.txt"] {
            let file = folder.appendingPathComponent(name)
            XCTAssertEqual(chmod(file.path, 0o200), 0)
            do {
                try await app.appState.meetings.export(record, to: exported)
                XCTFail("\(name): the export was written")
            } catch let error as CocoaError {
                XCTAssertEqual(error.code, .fileReadNoPermission, name)
                XCTAssertEqual((error.userInfo[NSFilePathErrorKey] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }, name)
            }
            XCTAssertEqual(chmod(file.path, 0o600), 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: exported.path), name)
        }
    }

    // MARK: - Prompts and settings

    func testAPromptChangeReachesTheNextDictation() async throws {
        var llm = LLMSettings()
        llm.isEnabled = true
        llm.provider = .openAICompatible
        let app = try FlowApp(self, general: accessOn(), llm: llm)
        await app.launch()
        await app.appState.saveLLMAPIKey("sk-or-v1-flow")
        let socket = try serve(app)
        let prompts = app.root.appendingPathComponent("prompts", isDirectory: true)

        _ = try await call(.promptsSet, PromptText(target: "api", text: "Fix the punctuation only."), as: PromptState.self, socket)
        let endpoint = ChatEndpoint(reply: "Lunch at noon?")
        await app.dictate(saying: "lunch at noon")

        let system = try XCTUnwrap(endpoint.requests.first?.content(of: "system"))
        XCTAssertTrue(system.contains("Fix the punctuation only."), "the next dictation uses the new prompt")
        XCTAssertEqual(try String(contentsOf: prompts.appendingPathComponent("api.md"), encoding: .utf8), "Fix the punctuation only.")

        _ = try await call(.promptsReset, TargetParams(target: "api"), as: PromptState.self, socket)
        XCTAssertEqual(app.appState.llmBaseSystemPrompt, MagicFormatEngine.openAICompatible.defaultPrompt)

        let escape = try await failure(.promptsSet, PromptText(target: "app:../api", text: "Overwritten?"), socket)
        XCTAssertEqual(escape.code, .invalidValue, "an app target cannot name a file outside the apps folder")
        XCTAssertEqual(
            try String(contentsOf: prompts.appendingPathComponent("api.md"), encoding: .utf8),
            MagicFormatEngine.openAICompatible.defaultPrompt
        )

        XCTAssertEqual(chmod(prompts.path, 0o500), 0)
        addTeardownBlock { _ = chmod(prompts.path, 0o700) }
        let refused = try await failure(.promptsSet, PromptText(target: "apple", text: "Lost?"), socket)
        XCTAssertEqual(refused.code, .saveFailed)
        let apple = try await call(.promptsShow, PromptShowParams(target: "apple"), as: PromptText.self, socket)
        XCTAssertEqual(apple.text, MagicFormatEngine.appleFoundationModels.defaultPrompt, "a failed write changes nothing")
    }

    func testSettingsChangeThroughTheirOwnSetters() async throws {
        let app = try FlowApp(self, general: accessOn())
        await app.launch()
        let socket = try serve(app)

        _ = try await call(.settingsSet, SettingSetParams(key: "sound-feedback", value: "on"), as: SettingValueResult.self, socket)
        XCTAssertTrue(app.appState.soundFeedbackEnabled)
        XCTAssertTrue(GeneralSettingsStore(userDefaults: app.defaults).load().soundFeedbackEnabled, "saved")

        let record = try await failure(.settingsSet, SettingSetParams(key: "when-a-call-starts", value: "record-automatically"), socket)
        XCTAssertEqual(record.code, .needsApproval)
        XCTAssertEqual(app.appState.meetings.settings.callStartAction, .ask)

        let magic = try await failure(.settingsSet, SettingSetParams(key: "magic-format", value: "on"), socket)
        XCTAssertEqual(magic.code, .needsApproval, "Automatic can fall back to the API endpoint")
        XCTAssertFalse(app.appState.llmEnabled)

        let apiEngine = try await failure(.settingsSet, SettingSetParams(key: "magic-format-engine", value: "api-endpoint"), socket)
        XCTAssertEqual(apiEngine.code, .needsApproval)
        _ = try await call(.settingsSet, SettingSetParams(key: "magic-format-engine", value: "local-model"), as: SettingValueResult.self, socket)
        _ = try await call(.settingsSet, SettingSetParams(key: "magic-format", value: "on"), as: SettingValueResult.self, socket)
        XCTAssertTrue(app.appState.llmEnabled, "an engine on the Mac can be chosen while Magic Format is off")
        XCTAssertEqual(app.appState.llmProvider, .localGemma)

        let access = try await failure(.settingsSet, SettingSetParams(key: "command-line-access", value: "off"), socket)
        XCTAssertEqual(access.code, .readOnly)
        XCTAssertTrue(app.appState.commandLineAccessEnabled)

        let list = try await call(.settingsList, EmptyParams(), as: SettingsListResult.self, socket)
        let theme = try XCTUnwrap(list.settings.first { $0.key == "theme" })
        XCTAssertEqual(theme.title, "Theme")
        XCTAssertEqual(theme.change, .yes)
    }

    func testTheTemplateEditorKeepsATemplateChangedFromTheCommandLine() async throws {
        let app = try FlowApp(self, general: accessOn())
        await app.launch()
        let socket = try serve(app)
        let meetings = app.appState.meetings
        // The editor opens with the list as it is now.
        let opened = await meetings.templates.templates()

        _ = try await call(.templatesSet, TemplateSetParams(id: MeetingTemplate.general.id, sections: "## Decisions"), as: TemplateDetail.self, socket)
        var drafts = opened
        let standUp = try XCTUnwrap(drafts.firstIndex { $0.id == MeetingTemplate.standUp.id })
        drafts[standUp].name = "Daily stand-up"
        // The same template that the command line changed, another field.
        let general = try XCTUnwrap(drafts.firstIndex { $0.id == MeetingTemplate.general.id })
        drafts[general].name = "Team meeting"
        try await meetings.saveTemplates(drafts, since: opened)

        let saved = await meetings.templates.templates()
        let savedGeneral = try XCTUnwrap(saved.first { $0.id == MeetingTemplate.general.id })
        XCTAssertEqual(savedGeneral.sections, "## Decisions", "the command line change stays")
        XCTAssertEqual(savedGeneral.name, "Team meeting", "the editor's change stays")
        XCTAssertEqual(saved.first { $0.id == MeetingTemplate.standUp.id }?.name, "Daily stand-up")

        let listed = try await call(.templatesList, EmptyParams(), as: TemplatesListResult.self, socket).templates
        meetings.updateSettings { $0.templateID = MeetingTemplate.oneOnOne.id }
        let listedAfterAPick = try await call(.templatesList, EmptyParams(), as: TemplatesListResult.self, socket).templates
        XCTAssertEqual(listed.first, TemplateItem(id: MeetingTemplate.automaticID, name: "Automatic", builtIn: true, edited: false, isDefault: true), "Automatic comes first, as the default")
        XCTAssertEqual(listed.filter(\.isDefault).map(\.id), [MeetingTemplate.automaticID])
        XCTAssertEqual(listedAfterAPick.filter(\.isDefault).map(\.id), [MeetingTemplate.oneOnOne.id])
    }

    // MARK: - Skill and server

    func testTheSkillInstallsOnlyItsOwnFiles() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let foreign = home.appendingPathComponent(".agents/skills/suniye/SKILL.md")
        try FileManager.default.createDirectory(at: foreign.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("---\nname: suniye\n---\nSomeone else's skill.\n".utf8).write(to: foreign)

        let install = try await runTool(["skill", "install", "--json"], socket: "", home: home)
        XCTAssertEqual(install.status, 0, install.errors)
        let claude = home.appendingPathComponent(".claude/skills/suniye/SKILL.md")
        let written = try String(contentsOf: claude, encoding: .utf8)
        XCTAssertTrue(written.contains("skill show"), written)
        XCTAssertEqual(try String(contentsOf: foreign, encoding: .utf8), "---\nname: suniye\n---\nSomeone else's skill.\n", "a foreign skill stays")

        try Data((written + "edited\n").utf8).write(to: claude)
        let status = try await runTool(["skill", "status"], socket: "", home: home)
        XCTAssertTrue(status.output.contains("\(claude.path): outdated"), status.output)
        XCTAssertTrue(status.output.contains("\(foreign.path): foreign"), status.output)

        let remove = try await runTool(["skill", "remove"], socket: "", home: home)
        XCTAssertEqual(remove.status, 0, remove.errors)
        XCTAssertFalse(FileManager.default.fileExists(atPath: claude.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))

        let guide = try await runTool(["skill", "show"], socket: "", home: home)
        XCTAssertTrue(guide.output.contains("suniye meetings notes append <id>"), "the guide lists commands from the command tree")
    }

    func testOnlyOneServerOwnsTheSocketAndAClosedClientStopsNothing() async throws {
        let app = try FlowApp(self, general: accessOn())
        await app.launch()
        let socket = try serve(app)
        let folder = URL(fileURLWithPath: socket).deletingLastPathComponent()
        let second = ControlServer(socketURL: folder.appendingPathComponent("c.sock"), lockURL: folder.appendingPathComponent("c.lock")) { _ in Data() }
        XCTAssertEqual(try second.start(), .notOwner)
        second.stop()

        // A client that sends and goes away before the answer.
        let line = try ControlProtocol.requestLine(method: .settingsList, params: EmptyParams())
        let sent = try await Task.detached { () -> (connected: Int32, written: Int) in
            let address = try SocketAddress(path: socket)
            let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            defer { Darwin.close(descriptor) }
            XCTAssertTrue(SocketIO.prepare(descriptor))
            let connected = address.withSockaddr { Darwin.connect(descriptor, $0, $1) }
            let written = line.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            return (connected, written)
        }.value
        XCTAssertEqual(sent.connected, 0)
        XCTAssertEqual(sent.written, line.count)

        let status = try await call(.appStatus, EmptyParams(), as: StatusResult.self, socket)
        XCTAssertTrue(status.commandLineAccess, "the server still answers")
    }

    // MARK: - Helpers

    private func accessOn() -> GeneralSettings {
        var general = GeneralSettings(onboardingProgress: .finished)
        general.commandLineAccessEnabled = true
        return general
    }

    private func store(_ app: FlowApp) -> MeetingStore {
        MeetingStore(rootDirectory: app.root.appendingPathComponent("meetings", isDirectory: true))
    }

    /// Writes a finished meeting into the flow app's meeting folder, before
    /// launch, as an earlier run of the app would have.
    @discardableResult
    private func seedMeeting(
        in app: FlowApp,
        id: UUID = UUID(),
        title: String,
        startedAt: Date,
        pauses: [MeetingPause] = [],
        lines: [(MeetingTrack, Double, Double, String)] = [],
        notes: String = "",
        summary: String? = nil
    ) async throws -> MeetingRecord {
        var record = MeetingRecord(id: id, title: title, startedAt: startedAt, tracks: [.you, .them], status: .done, templateID: "general", pauses: pauses)
        record.endedAt = startedAt.addingTimeInterval(1_800)
        let store = store(app)
        try await store.create(record)
        for (track, start, end, text) in lines {
            let rate = Double(MeetingAudioFormat.sampleRate)
            try await store.appendSegment(
                MeetingSegment(id: UUID(), track: track, audioStart: Int(start * rate), audioEnd: Int(end * rate), text: text),
                to: id
            )
        }
        try await store.saveNotes(notes, for: id)
        if let summary {
            try await store.saveSummary(summary, for: id)
        }
        return record
    }

    /// The server of the app on a socket in a short temporary folder: the
    /// flow app's own folder is too long for a socket path.
    private func serve(_ app: FlowApp) throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sc-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let socket = folder.appendingPathComponent("c.sock")
        _ = try SocketAddress(path: socket.path)
        let router = ControlRouter(appState: app.appState, toolPath: "/Applications/Suniye.app/Contents/Helpers/suniye")
        let server = ControlServer(socketURL: socket, lockURL: folder.appendingPathComponent("c.lock")) { line in
            await router.handle(line)
        }
        XCTAssertEqual(try server.start(), .serving)
        addTeardownBlock { @MainActor in
            server.stop()
            try? FileManager.default.removeItem(at: folder)
        }
        return socket.path
    }

    private func raw(_ line: String, _ socket: String) async throws -> Result<Data, ControlError> {
        let request = Data((line + "\n").utf8)
        let answer = try await Task.detached { try ControlClient(socketPath: socket).send(request, timeout: 10) }.value
        return try ControlResponse.parse(answer)
    }

    private func send<Params: Encodable>(_ method: ControlMethod, _ params: Params, _ socket: String) async throws -> Result<Data, ControlError> {
        let request = try ControlProtocol.requestLine(method: method, params: params)
        let answer = try await Task.detached { try ControlClient(socketPath: socket).send(request, timeout: 10) }.value
        return try ControlResponse.parse(answer)
    }

    private func call<Params: Encodable, Result: Decodable>(
        _ method: ControlMethod,
        _ params: Params,
        as type: Result.Type,
        _ socket: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> Result {
        switch try await send(method, params, socket) {
        case let .success(data):
            return try ControlProtocol.makeDecoder().decode(type, from: data)
        case let .failure(error):
            XCTFail("\(method.rawValue) failed: \(error.code.rawValue) \(error.message)", file: file, line: line)
            throw error
        }
    }

    private func failure<Params: Encodable>(_ method: ControlMethod, _ params: Params, _ socket: String, file: StaticString = #filePath, line: UInt = #line) async throws -> ControlError {
        switch try await send(method, params, socket) {
        case .success:
            XCTFail("\(method.rawValue) answered; an error was expected", file: file, line: line)
            throw ControlError(.internal, "no error")
        case let .failure(error):
            return error
        }
    }

    private struct ToolRun: Sendable {
        let status: Int32
        let output: String
        let errors: String
    }

    /// The tool inside the app that hosts the tests, on the test's socket.
    private func runTool(_ arguments: [String], socket: String, home: URL? = nil) async throws -> ToolRun {
        let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/suniye")
        return try await Task.detached {
            let process = Process()
            process.executableURL = tool
            process.arguments = arguments
            var environment = ProcessInfo.processInfo.environment
            environment["SUNIYE_CONTROL_SOCKET"] = socket
            if let home {
                environment["HOME"] = home.path
            }
            process.environment = environment
            let output = Pipe()
            let errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            try process.run()
            let out = output.fileHandleForReading.readDataToEndOfFile()
            let err = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return ToolRun(status: process.terminationStatus, output: String(decoding: out, as: UTF8.self), errors: String(decoding: err, as: UTF8.self))
        }.value
    }
}
