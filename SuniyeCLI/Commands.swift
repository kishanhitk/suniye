import ArgumentParser
import Foundation
import SuniyeControl

struct SuniyeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "suniye",
        abstract: "Read and change the Suniye dictation app on this Mac.",
        discussion: "Coding agents: run `suniye skill show` for the guide.",
        version: ToolInfo.version,
        subcommands: [
            Status.self, Version.self, Open.self, Meetings.self, History.self, Prompts.self,
            Vocabulary.self, Templates.self, Settings.self, Skill.self,
        ]
    )
}

enum ToolInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }
}

struct GlobalOptions: ParsableArguments {
    @Flag(help: "Print one JSON object, for scripts and agents.")
    var json = false

    @Flag(help: "Fail when Suniye is not running, instead of starting it in the background.")
    var noLaunch = false

    /// Sends one request and prints the result as JSON, or hands it to `text`.
    func run<Params: Encodable, Result: Decodable>(
        _ method: ControlMethod,
        _ params: Params,
        as type: Result.Type,
        text: (Result) throws -> Void
    ) throws {
        let data = try AppConnection.locate().call(method, params, launch: !noLaunch)
        if json {
            Output.json(data)
        } else {
            try text(Output.decode(type, data))
        }
    }
}

struct Status: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show the version, setup, permissions, models and command line access.")

    @OptionGroup var options: GlobalOptions

    func run() throws {
        try options.run(.appStatus, EmptyParams(), as: StatusResult.self) { status in
            Output.line("Suniye \(status.appVersion) (\(status.build)), \(status.variant)")
            Output.line("Command line access: \(status.commandLineAccess ? "on" : "off")")
            Output.line("Setup: \(status.setupComplete ? "done" : "not done")")
            Output.line("Microphone: \(status.microphone)")
            Output.line("Accessibility: \(status.accessibility)")
            Output.line("Dictation model: \(status.dictationModel) (\(status.dictationModelState))")
            Output.line("Magic Format: \(status.magicFormat ? "on" : "off"), engine \(status.magicFormatEngine)")
            Output.line("API key: \(status.apiKey)")
            Output.line("Meeting: \(status.meeting)" + (status.recordingMeetingId.map { " (\(Output.shortID($0)))" } ?? ""))
            Output.line("Command: \(status.cliPath)")
        }
    }
}

struct Version: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show the versions of this command, the app and the protocol.")

    @OptionGroup var options: GlobalOptions

    func run() throws {
        let data = try AppConnection.locate().call(.appVersion, EmptyParams(), launch: !options.noLaunch)
        let app = try Output.decode(VersionResult.self, data)
        if options.json {
            struct Versions: Encodable {
                let command: String
                let app: VersionResult
            }
            try Output.json(Versions(command: ToolInfo.version, app: app))
        } else {
            Output.line("suniye \(ToolInfo.version), protocol \(ControlProtocol.version)")
            Output.line("Suniye \(app.appVersion) (\(app.build)), \(app.variant), protocol \(app.protocolVersion)")
        }
    }
}

struct Open: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Open a page of Suniye.",
        discussion: "Pages: dashboard, meetings, vocabulary, style, settings, and settings/<pane> such as settings/general."
    )

    @OptionGroup var options: GlobalOptions

    @Argument(help: "The page.")
    var page = "dashboard"

    func run() throws {
        try options.run(.appOpen, OpenParams(page: page), as: DoneResult.self) { _ in }
    }
}
