import AppKit
import Foundation
import os
import SuniyeControl

/// The Suniye app that holds this tool, and its socket. The tool talks to
/// that app only, so Stable and Preview never answer each other.
struct AppConnection {
    static let answerTimeout: TimeInterval = 30
    static let startTimeout: TimeInterval = 10

    let appURL: URL
    let bundleIdentifier: String
    let variant: ControlVariant
    let toolPath: String
    let socketPath: String

    /// The tool must run from `<app>.app/Contents/Helpers/suniye`; a link to
    /// it, as in /usr/local/bin, counts.
    static func locate() throws -> AppConnection {
        let toolPath = try executablePath()
        let suffix = "/Contents/Helpers/suniye"
        guard toolPath.hasSuffix(".app" + suffix) else {
            throw ControlError(.notInApp, "This suniye is not inside Suniye.app (\(toolPath)). Run the one in Suniye.app/Contents/Helpers.")
        }
        let appURL = URL(fileURLWithPath: String(toolPath.dropLast(suffix.count)), isDirectory: true)
        guard let identifier = Bundle(url: appURL)?.bundleIdentifier else {
            throw ControlError(.notInApp, "Cannot read the app at \(appURL.path).")
        }
        let variant = ControlVariant(bundleIdentifier: identifier)
        let socketPath: String
        // A storage location the flow test of this tool points at its own socket.
        if let override = ProcessInfo.processInfo.environment["SUNIYE_CONTROL_SOCKET"], !override.isEmpty {
            socketPath = override
        } else if let runDirectory = ControlVariant.runDirectory() {
            socketPath = variant.socketURL(in: runDirectory).path
        } else {
            throw ControlError(.internal, "macOS reports no Application Support folder.")
        }
        return AppConnection(appURL: appURL, bundleIdentifier: identifier, variant: variant, toolPath: toolPath, socketPath: socketPath)
    }

    /// The result object of one request, as the app sent it.
    func call<Params: Encodable>(_ method: ControlMethod, _ params: Params, launch: Bool) throws -> Data {
        let request = try ControlProtocol.requestLine(method: method, params: params)
        guard request.count <= ControlProtocol.maximumRequestBytes else {
            throw ControlError(.invalidValue, "The text is larger than 1 MiB.")
        }
        let line = try send(request, launch: launch)
        switch try ControlResponse.parse(line) {
        case let .success(result):
            return result
        case let .failure(error):
            throw error
        }
    }

    private func send(_ request: Data, launch: Bool) throws -> Data {
        let client = ControlClient(socketPath: socketPath)
        do {
            return try client.send(request, timeout: Self.answerTimeout)
        } catch ControlClient.Failure.notListening {
            guard launch else {
                throw ControlError(
                    .appNotRunning,
                    isRunning ? Self.notAnsweringMessage : "Suniye is not running. Start it, or leave out --no-launch."
                )
            }
            return try startAndSend(request, client: client)
        } catch {
            throw Self.controlError(error)
        }
    }

    /// Starts the app in the background unless it already runs, then retries
    /// every 100 ms until `startTimeout` after the first try. The start does
    /// not hold the loop; a start error ends it.
    private func startAndSend(_ request: Data, client: ControlClient) throws -> Data {
        let startError = OSAllocatedUnfairLock<String?>(initialState: nil)
        let wasRunning = isRunning
        if !wasRunning {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.addsToRecentItems = false
            configuration.arguments = [ControlProtocol.launchedByToolArgument]
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
                if let error {
                    startError.withLock { $0 = error.localizedDescription }
                }
            }
        }
        let deadline = Date().addingTimeInterval(Self.startTimeout)
        while Date() < deadline {
            if let message = startError.withLock({ $0 }) {
                throw ControlError(.appNotRunning, "Suniye did not start: \(message)")
            }
            do {
                return try client.send(request, timeout: Self.answerTimeout)
            } catch ControlClient.Failure.notListening {
                Thread.sleep(forTimeInterval: 0.1)
            } catch {
                throw Self.controlError(error)
            }
        }
        throw ControlError(
            .appNotRunning,
            wasRunning
                ? Self.notAnsweringMessage
                : "Suniye did not answer in \(Int(Self.startTimeout)) s. See ~/Library/Application Support/Suniye/logs/app.log."
        )
    }

    /// An app of this bundle ID runs. It may be an older version, with no
    /// command line server, or a second copy that does not own the socket.
    private var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    private static let notAnsweringMessage =
        "Suniye is running but does not answer the command line: it may be an older version, or another copy of it. "
            + "See ~/Library/Application Support/Suniye/logs/app.log."

    private static func controlError(_ error: Error) -> ControlError {
        switch error {
        case let error as ControlError:
            return error
        case ControlClient.Failure.timedOut:
            return ControlError(.timeout, "Suniye did not answer in \(Int(answerTimeout)) s.")
        case let ControlClient.Failure.failed(message):
            return ControlError(.internal, message)
        default:
            return ControlError(.internal, error.localizedDescription)
        }
    }

    /// This executable with every link resolved.
    private static func executablePath() throws -> String {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size) + 1)
        guard _NSGetExecutablePath(&buffer, &size) == 0, let resolved = realpath(buffer, nil) else {
            throw ControlError(.notInApp, "Cannot find the path of this suniye.")
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
