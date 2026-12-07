import ArgumentParser
import Foundation
import SuniyeControl

/// Exit status: 0 success, 1 failure, 2 wrong usage. The parser's own code
/// for wrong usage is 64, so parse errors are mapped here.
@main
enum SuniyeMain {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let json = arguments.contains("--json")
        do {
            var command = try SuniyeCommand.parseAsRoot(arguments)
            try command.run()
        } catch let error as ControlError {
            Output.error(error, json: json)
            exit(error.code == .usage ? 2 : 1)
        } catch {
            let code = SuniyeCommand.exitCode(for: error)
            let message = SuniyeCommand.fullMessage(for: error)
            if code.isSuccess {
                // --help and --version.
                print(message)
                exit(0)
            }
            let usage = code == .validationFailure
            Output.error(ControlError(usage ? .usage : .internal, message), json: json)
            exit(usage ? 2 : 1)
        }
    }
}
