import ArgumentParser
import Foundation
import SuniyeControl

struct Settings: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Read and change settings by the names that Settings search uses.",
        discussion: "Settings that send text off the Mac, record, or change updates need your approval in Suniye; for now, change them in Settings.",
        subcommands: [List.self, Get.self, SetValue.self]
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the settings with their values.")

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run(.settingsList, EmptyParams(), as: SettingsListResult.self) { result in
                for setting in result.settings {
                    let change: String = switch setting.change {
                    case .yes: setting.values.map { "set: \($0.joined(separator: ", "))" } ?? "set"
                    case .someValues: "set: \((setting.values ?? []).joined(separator: ", "))"
                    case .approval: "change in Suniye"
                    case .no: "read only"
                    }
                    Output.line("\(setting.key): \(setting.value ?? "-")  [\(change)]")
                }
            }
        }
    }

    struct Get: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print one setting. input-device also lists the microphones.")

        @OptionGroup var options: GlobalOptions

        @Argument(help: "A key from settings list.")
        var key: String

        func run() throws {
            try options.run(.settingsGet, KeyParams(key: key), as: SettingValueResult.self) { result in
                Output.line("\(result.key): \(result.value ?? "-")")
                for device in result.devices ?? [] {
                    let marks = [device.selected ? "selected" : nil, device.available ? nil : "not available"].compactMap { $0 }
                    Output.line("  \(device.id)  \(device.name)" + (marks.isEmpty ? "" : "  (\(marks.joined(separator: ", ")))"))
                }
            }
        }
    }

    struct SetValue: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "set", abstract: "Change one setting.")

        @OptionGroup var options: GlobalOptions

        @Argument(help: "A key from settings list.")
        var key: String

        @Argument(help: "The new value.")
        var value: String

        func run() throws {
            try options.run(.settingsSet, SettingSetParams(key: key, value: value), as: SettingValueResult.self) { result in
                Output.line("\(result.key): \(result.value ?? "-")")
            }
        }
    }
}

/// The agent skill files. These commands work while Suniye is not running.
struct Skill: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Install, check or remove the skill that tells coding agents about this command.",
        subcommands: [Install.self, Status.self, Remove.self, Show.self]
    )

    struct Options: ParsableArguments {
        @Flag(help: "Print one JSON object, for scripts and agents.")
        var json = false
    }

    static func stub() throws -> SkillStub {
        let app = try AppConnection.locate()
        return SkillStub(variant: app.variant, bundleIdentifier: app.bundleIdentifier, toolPath: app.toolPath)
    }

    static func print(_ locations: [SkillStub.Location], json: Bool) throws {
        if json {
            struct Files: Encodable {
                let files: [SkillStub.Location]
            }
            try Output.json(Files(files: locations))
        } else {
            locations.forEach { Output.line("\($0.path): \($0.state.rawValue)") }
        }
    }

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Write the skill for Claude Code (~/.claude/skills) and other agents (~/.agents/skills).")

        @OptionGroup var options: Skill.Options

        @Flag(help: "Write over a skill of the same name that Suniye did not write.")
        var force = false

        func run() throws {
            let stub = try Skill.stub()
            // A translocated copy runs from a random path that changes at the next launch.
            guard !stub.toolPath.contains("/AppTranslocation/") else {
                throw ControlError(.invalidValue, "Move Suniye to Applications first, then install the skill.")
            }
            let locations: [SkillStub.Location]
            do {
                locations = try stub.install(home: SkillStub.homeDirectory(), force: force)
            } catch {
                throw ControlError(.saveFailed, "Cannot write the skill: \(error.localizedDescription)")
            }
            try Skill.print(locations, json: options.json)
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show whether each skill file is current, outdated, missing or foreign.")

        @OptionGroup var options: Skill.Options

        func run() throws {
            try Skill.print(try Skill.stub().locations(home: SkillStub.homeDirectory()), json: options.json)
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove the skill files that Suniye wrote.")

        @OptionGroup var options: Skill.Options

        func run() throws {
            let locations: [SkillStub.Location]
            do {
                locations = try Skill.stub().remove(home: SkillStub.homeDirectory())
            } catch let error as ControlError {
                throw error
            } catch {
                throw ControlError(.saveFailed, "Cannot remove the skill: \(error.localizedDescription)")
            }
            try Skill.print(locations, json: options.json)
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the guide for coding agents.")

        func run() throws {
            Output.line(Guide.text(command: try AppConnection.locate()))
        }
    }
}
