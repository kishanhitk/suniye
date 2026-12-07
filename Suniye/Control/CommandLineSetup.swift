import Foundation
import SuniyeControl

/// Set Up… in Settings: puts the suniye command on PATH, writes the agent
/// skill, and turns Command line access on.
@MainActor
struct CommandLineSetup {
    enum Outcome: Equatable {
        case done
        case failed(String)
    }

    /// `/usr/local/bin` in the app; a temporary folder in tests.
    let linkFolder: URL
    /// The home folder that holds `.claude` and `.agents`.
    let home: URL
    let appURL: URL
    let bundleIdentifier: String

    static var app: CommandLineSetup {
        CommandLineSetup(
            linkFolder: URL(fileURLWithPath: "/usr/local/bin", isDirectory: true),
            home: SkillStub.homeDirectory(),
            appURL: Bundle.main.bundleURL,
            bundleIdentifier: Bundle.main.bundleIdentifier ?? ""
        )
    }

    var variant: ControlVariant {
        ControlVariant(bundleIdentifier: bundleIdentifier)
    }

    var toolURL: URL {
        appURL.appendingPathComponent("Contents/Helpers/suniye", isDirectory: false)
    }

    var linkURL: URL {
        linkFolder.appendingPathComponent(variant.commandName, isDirectory: false)
    }

    /// A translocated copy runs from a random read-only path that changes at
    /// the next launch, so a link or a skill that names it would break.
    var isTranslocated: Bool {
        appURL.path.contains("/AppTranslocation/")
    }

    var stub: SkillStub {
        SkillStub(variant: variant, bundleIdentifier: bundleIdentifier, toolPath: toolURL.path)
    }

    /// The three steps in order; the first that fails stops the rest.
    func run(appState: AppState) async -> Outcome {
        guard !isTranslocated else {
            return .failed("Move \(AppIdentity.current.displayName) to Applications first.")
        }
        if case let .failed(message) = await link() {
            return .failed(message)
        }
        let locations: [SkillStub.Location]
        do {
            locations = try stub.install(home: home, force: false)
        } catch {
            return .failed("Couldn’t add the agent skill: \(error.localizedDescription)")
        }
        let foreign = locations.filter { $0.state == .foreign }.map(\.path)
        if !foreign.isEmpty {
            return .failed("Couldn’t add the agent skill: \(foreign.joined(separator: " and ")) \(foreign.count == 1 ? "is another skill" : "are other skills").")
        }
        appState.commandLineAccessEnabled = true
        AppLogger.shared.log(.info, "command line set up link=\(linkURL.path)")
        return .done
    }

    /// Rewrites this app's own skill stubs when they differ from what install
    /// writes now, for example after the app moved. Creates none.
    func refreshStubs() {
        guard !isTranslocated else { return }
        do {
            let rewritten = try stub.refresh(home: home)
            if !rewritten.isEmpty {
                AppLogger.shared.log(.info, "command line skill stubs refreshed count=\(rewritten.count)")
            }
        } catch {
            AppLogger.shared.log(.warning, "command line skill stubs not refreshed error=\(error.localizedDescription)")
        }
    }

    /// A link that points into some Suniye app is replaced; any other file
    /// stays. Without admin rights first, then through the macOS password
    /// dialog.
    func link() async -> Outcome {
        let fileManager = FileManager.default
        let path = linkURL.path
        if let target = try? fileManager.destinationOfSymbolicLink(atPath: path) {
            if target == toolURL.path {
                return .done
            }
            guard target.hasSuffix(".app/Contents/Helpers/suniye") else {
                return .failed("Couldn’t add the \(variant.commandName) command: \(path) is another program.")
            }
        } else if fileManager.fileExists(atPath: path) {
            return .failed("Couldn’t add the \(variant.commandName) command: \(path) is another program.")
        }
        do {
            try? fileManager.removeItem(atPath: path)
            try fileManager.createDirectory(at: linkFolder, withIntermediateDirectories: true)
            try fileManager.createSymbolicLink(atPath: path, withDestinationPath: toolURL.path)
            return .done
        } catch {
            return await linkAsAdmin()
        }
    }

    /// Both paths go to AppleScript as arguments and into the shell only
    /// through `quoted form of`.
    private func linkAsAdmin() async -> Outcome {
        let arguments = [
            "-e", "on run argv",
            "-e", "do shell script \"mkdir -p \" & quoted form of (item 3 of argv) & \" && ln -sfn \" & quoted form of (item 1 of argv) & \" \" & quoted form of (item 2 of argv) with administrator privileges",
            "-e", "end run",
            toolURL.path, linkURL.path, linkFolder.path,
        ]
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = arguments
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        // The password dialog can stay open for long; the handler waits for
        // the exit without holding a thread.
        let status: Int32 = await withCheckedContinuation { continuation in
            process.terminationHandler = { finished in
                continuation.resume(returning: finished.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: -1)
            }
        }
        guard status != 0 else {
            return .done
        }
        let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        AppLogger.shared.log(.warning, "command line link as admin failed status=\(status)")
        // AppleScript reports a canceled password dialog as error -128.
        if message.contains("-128") {
            return .failed("The password dialog was canceled.")
        }
        return .failed("Couldn’t add the \(variant.commandName) command to \(linkFolder.path).")
    }
}
