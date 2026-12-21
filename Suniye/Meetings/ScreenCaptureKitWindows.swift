import CoreGraphics
import ScreenCaptureKit
import Vision

/// Windows and window captures through ScreenCaptureKit, and their text
/// through Vision. The first window list without Screen Recording access
/// shows the macOS prompt, so callers check `hasAccess` first.
final class ScreenCaptureKitWindows: MeetingScreenCapturing {
    /// The windows of the last list, so a capture needs no list of its own.
    private var listed: [UInt32: SCWindow] = [:]

    func hasAccess() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    func requestAccess() {
        _ = CGRequestScreenCaptureAccess()
    }

    func windows() async throws -> [MeetingWindow] {
        let windows = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false).windows
        listed = Dictionary(windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        return windows.compactMap { window in
            guard let bundleID = window.owningApplication?.bundleIdentifier else { return nil }
            return MeetingWindow(
                id: window.windowID,
                bundleID: bundleID,
                title: window.title ?? "",
                layer: window.windowLayer,
                frame: window.frame,
                isOnScreen: window.isOnScreen
            )
        }
    }

    func capture(_ windowID: UInt32, maxSize: Int) async throws -> CGImage? {
        guard let window = listed[windowID] else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let pixels = CGSize(width: filter.contentRect.width * scale, height: filter.contentRect.height * scale)
        let fit = min(1, CGFloat(maxSize) / max(pixels.width, pixels.height, 1))
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(pixels.width * fit))
        configuration.height = max(1, Int(pixels.height * fit))
        configuration.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    /// The first text recognition of a process loads its model, which can
    /// take close to a minute.
    /// A cancel of the calling task cancels the request.
    @concurrent
    nonisolated func text(in image: CGImage) async -> String {
        nonisolated(unsafe) let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        do {
            try await withTaskCancellationHandler {
                try VNImageRequestHandler(cgImage: image).perform([request])
            } onCancel: {
                request.cancel()
            }
        } catch {
            let code = error as NSError
            AppLogger.shared.log(.error, "snapshot text not read domain=\(code.domain) code=\(code.code) error=\(code.localizedDescription)")
            return ""
        }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " / ")
    }
}
