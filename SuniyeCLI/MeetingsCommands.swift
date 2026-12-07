import ArgumentParser
import Foundation
import SuniyeControl

extension MeetingPart: @retroactive ExpressibleByArgument {}

struct Meetings: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Read meeting summaries, notes and transcripts; rename meetings; add to their notes.",
        subcommands: [List.self, Show.self, Search.self, Export.self, Rename.self, Notes.self]
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List meetings, newest first.")

        @OptionGroup var options: GlobalOptions

        @Option(help: "Only meetings that started since then: 7d, 24h, 30m, 2026-11-20.")
        var since: String?

        @Option(help: "How many meetings (default 20).")
        var limit: Int?

        @Flag(help: "Every meeting.")
        var all = false

        func run() throws {
            let params = ListParams(since: try since.map { try Parse.since($0) }, limit: limit, all: all)
            try options.run(.meetingsList, params, as: MeetingsListResult.self) { result in
                for meeting in result.meetings {
                    Output.line([
                        Output.shortID(meeting.id),
                        Output.date(meeting.startedAt),
                        Output.duration(meeting.durationSeconds),
                        meeting.status,
                        meeting.title,
                    ].joined(separator: "  "))
                }
            }
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show the summary, notes, transcript or all of a meeting.")

        @OptionGroup var options: GlobalOptions

        @Argument(help: "A meeting ID, its first 4 or more characters, or latest.")
        var id: String

        @Option(help: "summary, notes, transcript or all (the Markdown export).")
        var part: MeetingPart = .summary

        @Option(help: "Transcript lines from this time on the meeting page's clock, such as 10:00.")
        var from: String?

        @Option(help: "Transcript lines before this time, such as 25:00.")
        var to: String?

        func validate() throws {
            if part != .transcript, from != nil || to != nil {
                throw ValidationError("--from and --to work with --part transcript.")
            }
        }

        func run() throws {
            let params = MeetingShowParams(
                id: id,
                part: part,
                fromMs: try from.map { try Parse.clock($0, option: "--from") },
                toMs: try to.map { try Parse.clock($0, option: "--to") }
            )
            try options.run(.meetingsShow, params, as: MeetingShowResult.self) { result in
                switch result.part {
                case .summary:
                    Output.line(result.hasSummary ? result.summary ?? "" : "This meeting has no summary (\(result.status)).")
                case .notes:
                    Output.line(result.notes ?? "")
                case .transcript:
                    for line in result.lines ?? [] {
                        Output.line("[\(line.time)] " + (line.speaker.map { "\($0): " } ?? "") + line.text)
                    }
                case .all:
                    Output.line(result.markdown ?? "")
                }
            }
        }
    }

    struct Search: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Find meetings whose title, summary, notes or transcript has the text.")

        @OptionGroup var options: GlobalOptions

        @Argument(help: "The text to find.")
        var text: String

        @Option(help: "How many meetings (default 20).")
        var limit: Int?

        func run() throws {
            try options.run(.meetingsSearch, SearchParams(text: text, limit: limit), as: MeetingsSearchResult.self) { result in
                for match in result.matches {
                    Output.line("\(Output.shortID(match.id))  \(Output.date(match.startedAt))  \(match.title)")
                    Output.line("    \(match.line)")
                }
            }
        }
    }

    struct Export: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Write a meeting as Markdown to a file and print its path.")

        @OptionGroup var options: GlobalOptions

        @Argument(help: "A meeting ID, its first 4 or more characters, or latest.")
        var id: String

        @Option(help: "The file to write.")
        var out: String

        @Flag(help: "Write over the file when it exists.")
        var force = false

        func run() throws {
            let url = URL(fileURLWithPath: out, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true))
                .standardizedFileURL
            if !force, FileManager.default.fileExists(atPath: url.path) {
                throw ControlError(.fileExists, "\(url.path) exists. Add --force to write over it.")
            }
            let data = try AppConnection.locate().call(.meetingsShow, MeetingShowParams(id: id, part: .all), launch: !options.noLaunch)
            let result = try Output.decode(MeetingShowResult.self, data)
            do {
                // .withoutOverwriting also refuses a file made while the app answered.
                // Foundation stops the process when it comes with .atomic.
                try Data((result.markdown ?? "").utf8).write(to: url, options: force ? .atomic : .withoutOverwriting)
            } catch CocoaError.fileWriteFileExists {
                throw ControlError(.fileExists, "\(url.path) exists. Add --force to write over it.")
            } catch {
                throw ControlError(.saveFailed, "Cannot write \(url.path): \(error.localizedDescription)")
            }
            if options.json {
                struct Written: Encodable {
                    let id: String
                    let path: String
                }
                try Output.json(Written(id: result.id, path: url.path))
            } else {
                Output.line(url.path)
            }
        }
    }

    struct Rename: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Set the title of a meeting.")

        @OptionGroup var options: GlobalOptions

        @Argument(help: "A meeting ID, its first 4 or more characters, or latest.")
        var id: String

        @Argument(help: "The new title.")
        var title: String

        func run() throws {
            try options.run(.meetingsRename, MeetingRenameParams(id: id, title: title), as: MeetingResult.self) { result in
                Output.line("\(Output.shortID(result.meeting.id))  \(result.meeting.title)")
            }
        }
    }

    struct Notes: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Change the notes of a meeting.",
            subcommands: [Append.self]
        )

        struct Append: ParsableCommand {
            static let configuration = CommandConfiguration(
                abstract: "Add text as a new paragraph at the end of a meeting's notes.",
                discussion: "Text typed on the open meeting page stays; the added text goes after it."
            )

            @OptionGroup var options: GlobalOptions

            @Argument(help: "A meeting ID, its first 4 or more characters, or latest.")
            var id: String

            @Option(help: "The text to add.")
            var text: String?

            @Flag(help: "Read the text to add from standard input.")
            var stdin = false

            func run() throws {
                let added = try Parse.text(text: text, stdin: stdin, file: nil)
                try options.run(.meetingsNotesAppend, NotesAppendParams(id: id, text: added), as: NotesAppendResult.self) { result in
                    Output.line("Added to the notes of \(Output.shortID(result.id)). They now have \(result.notesCharacters) characters.")
                }
            }
        }
    }
}
