import ArgumentParser
import Foundation
import SuniyeControl

struct History: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Read the dictation history.",
        subcommands: [List.self, Show.self, Search.self]
    )

    static func print(_ dictations: [DictationItem]) {
        for item in dictations {
            Output.line([
                Output.shortID(item.id),
                Output.date(item.createdAt),
                "\(item.words) words",
                item.app ?? "-",
                item.preview.replacingOccurrences(of: "\n", with: " "),
            ].joined(separator: "  "))
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List dictations, newest first.")

        @OptionGroup var options: GlobalOptions

        @Option(help: "Only dictations since then: 7d, 24h, 30m, 2026-11-20.")
        var since: String?

        @Option(help: "How many dictations (default 20).")
        var limit: Int?

        @Flag(help: "Every dictation.")
        var all = false

        @Option(help: "Only dictations into the app with this bundle ID.")
        var app: String?

        func run() throws {
            let params = ListParams(since: try since.map { try Parse.since($0) }, limit: limit, all: all, app: app)
            try options.run(.historyList, params, as: HistoryListResult.self) { History.print($0.dictations) }
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show a dictation, and its text before Magic Format.")

        @OptionGroup var options: GlobalOptions

        @Argument(help: "A dictation ID, its first 4 or more characters, or last.")
        var id: String

        func run() throws {
            try options.run(.historyShow, IDParams(id: id), as: DictationDetail.self) { item in
                Output.line(item.text)
                if let raw = item.rawText, raw != item.text {
                    Output.line()
                    Output.line("Before Magic Format:")
                    Output.line(raw)
                }
            }
        }
    }

    struct Search: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Find dictations that have the text.")

        @OptionGroup var options: GlobalOptions

        @Argument(help: "The text to find.")
        var text: String

        @Option(help: "How many dictations (default 20).")
        var limit: Int?

        func run() throws {
            try options.run(.historySearch, SearchParams(text: text, limit: limit), as: HistoryListResult.self) { History.print($0.dictations) }
        }
    }
}

struct Prompts: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Read and change the Magic Format prompts.",
        discussion: "Targets: apple, local-gemma, api, and app:<bundle id> for an app's own style. A change applies to the next dictation.",
        subcommands: [List.self, Show.self, SetPrompt.self, Reset.self]
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the prompts: the engine prompts, then the app styles.")

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run(.promptsList, EmptyParams(), as: PromptsListResult.self) { result in
                for prompt in result.prompts {
                    var marks: [String] = []
                    if prompt.active { marks.append("active") }
                    if prompt.edited { marks.append("edited") }
                    Output.line([prompt.target, prompt.appName ?? "", marks.joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: "  "))
                }
            }
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print a prompt.")

        @OptionGroup var options: GlobalOptions

        @Argument(help: "apple, local-gemma, api or app:<bundle id>.")
        var target: String

        @Flag(name: .customLong("default"), help: "The shipped prompt instead of the current one.")
        var shipped = false

        func run() throws {
            try options.run(.promptsShow, PromptShowParams(target: target, shipped: shipped), as: PromptText.self) { Output.line($0.text) }
        }
    }

    struct SetPrompt: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "set",
            abstract: "Replace a prompt. An app's style is added when it has none."
        )

        @OptionGroup var options: GlobalOptions

        @Argument(help: "apple, local-gemma, api or app:<bundle id>.")
        var target: String

        @Option(help: "Read the prompt from this file.")
        var file: String?

        @Flag(help: "Read the prompt from standard input.")
        var stdin = false

        func run() throws {
            let text = try Parse.text(text: nil, stdin: stdin, file: file)
            try options.run(.promptsSet, PromptText(target: target, text: text), as: PromptState.self) { state in
                Output.line("\(state.target): saved.")
            }
        }
    }

    struct Reset: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Put back the shipped prompt. For app:<bundle id>, remove the app's style, as Remove does in Suniye."
        )

        @OptionGroup var options: GlobalOptions

        @Argument(help: "apple, local-gemma, api or app:<bundle id>.")
        var target: String

        func run() throws {
            try options.run(.promptsReset, TargetParams(target: target), as: PromptState.self) { state in
                Output.line(state.target.hasPrefix("app:") ? "\(state.target): removed." : "\(state.target): back to the shipped prompt.")
            }
        }
    }
}

struct Vocabulary: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Read and change the vocabulary: words Magic Format spells your way.",
        subcommands: [List.self, Add.self, Remove.self]
    )

    static func print(_ result: VocabularyResult) {
        result.words.forEach { Output.line($0) }
        if !result.learned.isEmpty {
            Output.line()
            Output.line("Learned from your edits:")
            result.learned.forEach { Output.line($0) }
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the words.")

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run(.vocabularyList, EmptyParams(), as: VocabularyResult.self, text: Vocabulary.print)
        }
    }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Add words.")

        @OptionGroup var options: GlobalOptions

        @Argument(help: "One or more words.")
        var words: [String]

        func run() throws {
            try options.run(.vocabularyAdd, WordsParams(words: words), as: VocabularyResult.self, text: Vocabulary.print)
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove words, also learned ones.")

        @OptionGroup var options: GlobalOptions

        @Argument(help: "One or more words.")
        var words: [String]

        func run() throws {
            try options.run(.vocabularyRemove, WordsParams(words: words), as: VocabularyResult.self, text: Vocabulary.print)
        }
    }
}

struct Templates: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Read and change the meeting summary templates.",
        subcommands: [List.self, Show.self, SetTemplate.self]
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the templates.")

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run(.templatesList, EmptyParams(), as: TemplatesListResult.self) { result in
                for template in result.templates {
                    var marks: [String] = []
                    if template.isDefault { marks.append("default") }
                    if template.edited { marks.append("edited") }
                    if !template.builtIn { marks.append("yours") }
                    Output.line([template.id, template.name, marks.joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: "  "))
                }
            }
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the sections of a template.")

        @OptionGroup var options: GlobalOptions

        @Argument(help: "A template ID from templates list.")
        var id: String

        func run() throws {
            try options.run(.templatesShow, IDParams(id: id), as: TemplateDetail.self) { Output.line($0.sections) }
        }
    }

    struct SetTemplate: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "set", abstract: "Replace the sections of a template.")

        @OptionGroup var options: GlobalOptions

        @Argument(help: "A template ID from templates list.")
        var id: String

        @Option(help: "Read the sections from this file.")
        var file: String?

        @Flag(help: "Read the sections from standard input.")
        var stdin = false

        func run() throws {
            let sections = try Parse.text(text: nil, stdin: stdin, file: file)
            try options.run(.templatesSet, TemplateSetParams(id: id, sections: sections), as: TemplateDetail.self) { template in
                Output.line("\(template.id): saved.")
            }
        }
    }
}
