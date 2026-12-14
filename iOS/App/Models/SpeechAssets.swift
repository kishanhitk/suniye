import Foundation
import Observation
import os

/// Apple's English speech model, which the keyboard and the app use until Nano is ready, and
/// for live words. Only the app can download it and ask iOS to keep it.
@Observable
final class SpeechAssets {
    enum Status: Equatable {
        case checking
        case ready
        case unsupported
        case failed
    }

    private(set) var status = Status.checking
    @ObservationIgnored private var installing: Task<Void, Never>?
    private static let log = Logger(subsystem: "dev.suniye.ios", category: "speech")

    /// Installs the model, or waits for the install that runs. Returns at once when the model is
    /// ready or the phone has none.
    func install() async {
        if installing == nil {
            guard status == .checking || status == .failed else { return }
            installing = Task {
                status = .checking
                status = await Self.installModel()
                installing = nil
            }
        }
        await installing?.value
    }

    private static func installModel() async -> Status {
        guard let model = await SpeechModel.make() else { return .unsupported }
        if await model.isInstalled { return .ready }
        do {
            try await model.install()
            return .ready
        } catch {
            log.error("The speech model did not install: \(error, privacy: .public)")
            return .failed
        }
    }
}
