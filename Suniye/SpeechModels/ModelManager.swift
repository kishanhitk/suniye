import Foundation
import os
import SuniyeAnalytics

/// Outcome of asking whether a built-in, download-free model can be the default.
enum SystemDefaultModelCheck: Equatable {
    case ready(ASRModelID)
    /// `detail` is for the local log only; analytics gets `reason`.
    case unavailable(reason: SystemDefaultModelReason, detail: String)
}

final class ModelManager {
    enum ModelError: LocalizedError {
        case appSupportUnavailable
        case invalidResponse
        case httpStatus(Int, host: String)
        case unknownModel
        case extractFailed(String)
        case checksumMismatch(String)

        var errorDescription: String? {
            switch self {
            case .appSupportUnavailable:
                return "Unable to resolve Application Support directory"
            case .invalidResponse:
                return "Model download response was invalid"
            case let .httpStatus(status, host):
                return "Model download failed: HTTP \(status) from \(host)"
            case .unknownModel:
                return "The selected model is not supported by this build"
            case let .extractFailed(reason):
                return "Model extraction failed: \(reason)"
            case let .checksumMismatch(file):
                return "Downloaded model file failed verification: \(file)"
            }
        }
    }

    /// How long a request to the primary host of a file that has a fallback host can
    /// wait for data before the download moves to the fallback host.
    private static let primaryHostRequestTimeout: TimeInterval = 15

    private let applicationSupportDirectory: URL?
    private let urlSessionConfiguration: URLSessionConfiguration
    private let primaryHostSessionConfiguration: URLSessionConfiguration
    private let entries: [ASRModelCatalogEntry]

    init(
        applicationSupportDirectory: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        urlSessionConfiguration: URLSessionConfiguration = .default,
        entries: [ASRModelCatalogEntry] = ASRModelCatalog.entries
    ) {
        self.applicationSupportDirectory = applicationSupportDirectory
        self.urlSessionConfiguration = urlSessionConfiguration
        primaryHostSessionConfiguration = urlSessionConfiguration.copy() as! URLSessionConfiguration
        primaryHostSessionConfiguration.timeoutIntervalForRequest = Self.primaryHostRequestTimeout
        self.entries = entries
    }

    /// Catalog entries usable on the current device. Entries the device can't run
    /// (Apple SpeechTranscriber before macOS 26, Qwen3-ASR on Intel) are filtered
    /// out, which cascades through installed-model discovery, fallback, and the UI.
    var catalog: [ASRModelCatalogEntry] {
        entries.filter(\.isAvailableOnThisDevice)
    }

    var fallbackOrder: [ASRModelID] {
        ASRModelCatalog.fallbackOrder
    }

    func modelsRootDirectoryURL() throws -> URL {
        guard let appSupport = applicationSupportDirectory else {
            throw ModelError.appSupportUnavailable
        }

        let dir = appSupport
            .appendingPathComponent(AppSupportDirectory.name, isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func modelDirectoryURL(for modelID: ASRModelID) throws -> URL {
        let entry = catalogEntry(for: modelID)
        guard !entry.isSystemManaged else {
            throw ModelError.unknownModel
        }
        return try modelsRootDirectoryURL()
            .appendingPathComponent(entry.directoryName, isDirectory: true)
    }

    func isInstalled(_ modelID: ASRModelID) -> Bool {
        let entry = catalogEntry(for: modelID)
        if entry.isSystemManaged {
            // "Installed" for a system-managed model means the OS can run it; the
            // per-locale asset is ensured lazily at load time.
            return entry.isAvailableOnThisDevice
        }
        do {
            let dir = try modelDirectoryURL(for: modelID)
            return entry.manifest.requiredRelativePaths.allSatisfy {
                FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
            }
        } catch {
            return false
        }
    }

    /// Whether a system-managed model's actual on-device asset is present (async, since it
    /// queries the OS). For file-based models this mirrors `isInstalled`.
    func isSystemManagedAssetInstalled(_ modelID: ASRModelID) async -> Bool {
        guard catalogEntry(for: modelID).isSystemManaged else {
            return isInstalled(modelID)
        }
        if #available(macOS 26, *) {
            return await AppleSpeechAssetInstaller.isInstalled()
        }
        return false
    }

    func systemDefaultModelCheck() async -> SystemDefaultModelCheck {
        await AppleSpeechDefaultCheck.run()
    }

    func installedModels() -> [ASRModelID] {
        // System-managed models (Apple Speech) are always "available" on a supported
        // OS, so they never count as downloaded files here: a fresh install adopts one
        // only through `systemDefaultModelCheck`, which proves it actually runs.
        catalog
            .filter { !$0.isSystemManaged }
            .map(\.id)
            .filter(isInstalled)
    }

    func makeRecognizerConfig(for modelID: ASRModelID) throws -> RecognizerConfig {
        let entry = try installedEntry(for: modelID)

        if entry.isSystemManaged {
            // No file paths: the routing service dispatches this to the Apple engine,
            // which resolves the locale (empty hint → the user's current locale).
            return RecognizerConfig(
                modelID: modelID,
                family: entry.family,
                tokensPath: "",
                numThreads: 4,
                language: entry.languageHint,
                task: entry.taskHint,
                modelType: entry.recognizerModelType,
                useInverseTextNormalization: entry.useInverseTextNormalization
            )
        }

        let dir = try modelDirectoryURL(for: modelID)

        func path(_ relativePath: String?) -> String? {
            relativePath.map { dir.appendingPathComponent($0).path }
        }

        return RecognizerConfig(
            modelID: modelID,
            family: entry.family,
            tokensPath: dir.appendingPathComponent(entry.manifest.tokens).path,
            numThreads: 4,
            encoderPath: path(entry.manifest.encoder),
            decoderPath: path(entry.manifest.decoder),
            joinerPath: path(entry.manifest.joiner),
            preprocessorPath: path(entry.manifest.preprocessor),
            uncachedDecoderPath: path(entry.manifest.uncachedDecoder),
            cachedDecoderPath: path(entry.manifest.cachedDecoder),
            modelPath: path(entry.manifest.model),
            language: entry.languageHint,
            task: entry.taskHint,
            modelType: entry.recognizerModelType,
            useInverseTextNormalization: entry.useInverseTextNormalization
        )
    }

    func downloadAndExtractModel(_ modelID: ASRModelID, progress: @escaping @Sendable (Double) -> Void) async throws {
        let entry = try installedEntry(for: modelID)

        if entry.isSystemManaged {
            // The OS owns the asset, but the first fetch for an uncached locale can be a
            // large download — run it here so it flows through the normal progress UI
            // rather than stalling silently inside loadModel. On an OS/device where the
            // provider isn't available there is nothing to fetch.
            if #available(macOS 26, *), AppleSpeechSupport.isAvailable {
                _ = try await AppleSpeechAssetInstaller.ensureInstalled(progress: progress)
            } else {
                progress(1)
            }
            return
        }

        let modelsRootDirectory = try modelsRootDirectoryURL()
        let stagingContainer = try makeStagingContainer(in: modelsRootDirectory, for: entry)
        defer {
            if FileManager.default.fileExists(atPath: stagingContainer.path) {
                try? FileManager.default.removeItem(at: stagingContainer)
            }
        }

        let stagedModelDirectory = stagingContainer.appendingPathComponent(entry.directoryName, isDirectory: true)

        switch entry.downloadSource {
        case let .archive(url):
            let downloader = DownloadDelegate(
                progress: progress,
                fallbackExpectedSizeBytes: entry.estimatedSizeBytes,
                temporaryFileBasename: entry.directoryName
            )
            let session = URLSession(configuration: urlSessionConfiguration, delegate: downloader, delegateQueue: nil)
            defer {
                session.finishTasksAndInvalidate()
            }

            let (archiveURL, response) = try await downloader.download(from: url, using: session)
            defer {
                if FileManager.default.fileExists(atPath: archiveURL.path) {
                    try? FileManager.default.removeItem(at: archiveURL)
                }
            }

            try Self.checkStatus(of: response, for: url)

            try Task.checkCancellation()
            try extract(archive: archiveURL, into: stagingContainer)
            try Task.checkCancellation()
        case let .remoteFiles(files):
            try await downloadRemoteFiles(files, into: stagedModelDirectory, progress: progress)
        case .systemManaged:
            // Unreachable: system-managed entries return early above. Kept for exhaustiveness.
            return
        }

        try Task.checkCancellation()
        try Self.validateInstall(entry, at: stagedModelDirectory)
        let liveModelDirectory = modelsRootDirectory.appendingPathComponent(entry.directoryName, isDirectory: true)
        try Task.checkCancellation()
        try Self.replaceInstalledModel(at: liveModelDirectory, with: stagedModelDirectory)
        progress(1)
    }

    func expectedDownloadSizeBytes(for modelID: ASRModelID) -> Int64 {
        catalogEntry(for: modelID).estimatedSizeBytes
    }

    func installedByteCount(for modelID: ASRModelID) -> Int64 {
        if catalogEntry(for: modelID).isSystemManaged {
            return 0
        }
        guard let directoryURL = try? modelDirectoryURL(for: modelID),
              let enumerator = FileManager.default.enumerator(
                  at: directoryURL,
                  includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return 0
        }

        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set([.isRegularFileKey, .fileSizeKey]))
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    func deleteModel(_ modelID: ASRModelID) throws {
        if catalogEntry(for: modelID).isSystemManaged {
            return
        }
        let modelDirectory = try modelDirectoryURL(for: modelID)
        if FileManager.default.fileExists(atPath: modelDirectory.path) {
            try FileManager.default.removeItem(at: modelDirectory)
        }
    }

    private func installedEntry(for modelID: ASRModelID) throws -> ASRModelCatalogEntry {
        let entry = catalogEntry(for: modelID)
        return entry
    }

    private func catalogEntry(for modelID: ASRModelID) -> ASRModelCatalogEntry {
        guard let entry = entries.first(where: { $0.id == modelID }) else {
            preconditionFailure("Missing ASR model catalog entry for \(modelID.rawValue)")
        }
        return entry
    }

    private func makeStagingContainer(in modelsRootDirectory: URL, for entry: ASRModelCatalogEntry) throws -> URL {
        let stagingContainer = modelsRootDirectory
            .appendingPathComponent(".\(entry.directoryName)-staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingContainer, withIntermediateDirectories: true)
        return stagingContainer
    }

    private func extract(archive: URL, into destination: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-xjf", archive.path, "-C", destination.path]

        let stderr = Pipe()
        process.standardError = stderr

        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let data = stderr.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: data, encoding: .utf8) ?? "unknown tar error"
            throw ModelError.extractFailed(message)
        }
    }

    /// Downloads each file from its own URL. After that host fails once, each later file
    /// that has fallback parts comes from the fallback host.
    private func downloadRemoteFiles(
        _ files: [ASRModelRemoteFile],
        into modelDirectory: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try FileManager.default.createDirectory(at: modelDirectory, withIntermediateDirectories: true)

        let tracker = DownloadProgressTracker(
            totalBytes: files.reduce(Int64(0)) { $0 + $1.expectedSizeBytes },
            report: progress
        )
        var primaryHostFailed = false

        for file in files {
            try Task.checkCancellation()
            let destinationURL = modelDirectory.appendingPathComponent(file.destinationRelativePath)
            try FileManager.default.createDirectory(
                at: destinationURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }

            var useFallbackHost = primaryHostFailed && !file.fallbackParts.isEmpty
            if !useFallbackHost {
                do {
                    try await Self.downloadFromPrimaryHost(
                        file,
                        to: destinationURL,
                        configuration: file.fallbackParts.isEmpty ? urlSessionConfiguration : primaryHostSessionConfiguration,
                        tracker: tracker
                    )
                } catch {
                    Self.logFailure(error, host: file.remoteURL, file: file.destinationRelativePath)
                    guard !file.fallbackParts.isEmpty, Self.isHostFailure(error) else {
                        throw error
                    }
                    primaryHostFailed = true
                    useFallbackHost = true
                    tracker.restartFile()
                }
            }
            if useFallbackHost {
                try await downloadFromFallbackHost(file, to: destinationURL, tracker: tracker)
            }
            tracker.finishFile(bytes: file.expectedSizeBytes)
        }
    }

    private func downloadFromFallbackHost(
        _ file: ASRModelRemoteFile,
        to destinationURL: URL,
        tracker: DownloadProgressTracker
    ) async throws {
        do {
            try await Self.downloadParts(of: file, to: destinationURL, configuration: urlSessionConfiguration, tracker: tracker)
        } catch {
            Self.logFailure(error, host: file.fallbackParts[0].url, file: file.destinationRelativePath)
            throw error
        }
    }

    /// Logs each failed file with its host. The error that reaches the caller does not
    /// name the host of a network error, and a failure that the fallback host recovers
    /// from does not reach the caller.
    private static func logFailure(_ error: Error, host url: URL, file: String) {
        let detail: String
        switch error {
        case is CancellationError:
            return
        case let urlError as URLError where urlError.code == .cancelled:
            return
        case let ModelError.httpStatus(status, responseHost):
            detail = "status=\(status) responseHost=\(responseHost)"
        case let urlError as URLError:
            detail = "urlError=\(urlError.code.rawValue)"
        default:
            detail = "error=\(error.localizedDescription)"
        }
        AppLogger.shared.log(.warning, "model file download failed host=\(url.host() ?? url.absoluteString) file=\(file) \(detail)")
    }

    @concurrent
    private static func downloadFromPrimaryHost(
        _ file: ASRModelRemoteFile,
        to destinationURL: URL,
        configuration: URLSessionConfiguration,
        tracker: DownloadProgressTracker
    ) async throws {
        let downloadedURL = try await fetch(
            file.remoteURL,
            sizeBytes: file.expectedSizeBytes,
            sha256: file.sha256,
            name: file.destinationRelativePath,
            configuration: configuration
        ) { fraction in
            tracker.update(slot: 0, bytes: Int64(fraction * Double(file.expectedSizeBytes)))
        }
        defer {
            try? FileManager.default.removeItem(at: downloadedURL)
        }
        try FileManager.default.moveItem(at: downloadedURL, to: destinationURL)
    }

    /// Downloads the parts at the same time and joins them in order into `destinationURL`.
    /// Each part and the joined file must match their SHA-256.
    @concurrent
    private static func downloadParts(
        of file: ASRModelRemoteFile,
        to destinationURL: URL,
        configuration: URLSessionConfiguration,
        tracker: DownloadProgressTracker
    ) async throws {
        let parts = file.fallbackParts
        let partURLs = try await withThrowingTaskGroup(of: (Int, URL).self) { group in
            for (index, part) in parts.enumerated() {
                group.addTask {
                    let url = try await fetch(
                        part.url,
                        sizeBytes: part.sizeBytes,
                        sha256: part.sha256,
                        name: part.url.lastPathComponent,
                        configuration: configuration
                    ) { fraction in
                        tracker.update(slot: index, bytes: Int64(fraction * Double(part.sizeBytes)))
                    }
                    return (index, url)
                }
            }

            var downloaded = [URL?](repeating: nil, count: parts.count)
            do {
                for try await (index, url) in group {
                    downloaded[index] = url
                }
            } catch {
                group.cancelAll()
                while let result = await group.nextResult() {
                    if case let .success((_, url)) = result {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
                for case let url? in downloaded {
                    try? FileManager.default.removeItem(at: url)
                }
                throw error
            }
            return downloaded.compactMap { $0 }
        }
        defer {
            for url in partURLs {
                try? FileManager.default.removeItem(at: url)
            }
        }

        try join(partURLs, into: destinationURL)
        guard try ModelDownloadSupport.sha256Hex(of: destinationURL) == file.sha256 else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw ModelError.checksumMismatch(file.destinationRelativePath)
        }
    }

    /// Moves the first part to `destinationURL` and appends the other parts to it.
    private nonisolated static func join(_ parts: [URL], into destinationURL: URL) throws {
        guard let first = parts.first else {
            throw ModelError.invalidResponse
        }
        try FileManager.default.moveItem(at: first, to: destinationURL)
        let output = try FileHandle(forWritingTo: destinationURL)
        defer {
            try? output.close()
        }
        try output.seekToEnd()
        for part in parts.dropFirst() {
            let input = try FileHandle(forReadingFrom: part)
            defer {
                try? input.close()
            }
            var reading = true
            while reading {
                reading = try autoreleasepool {
                    guard let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }
                    try Task.checkCancellation()
                    try output.write(contentsOf: chunk)
                    return true
                }
            }
        }
    }

    /// Downloads `url` to a temporary file that the caller owns, and checks the HTTP
    /// status and the SHA-256 of the file.
    @concurrent
    private static func fetch(
        _ url: URL,
        sizeBytes: Int64,
        sha256: String,
        name: String,
        configuration: URLSessionConfiguration,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let downloader = DownloadDelegate(
            progress: progress,
            fallbackExpectedSizeBytes: sizeBytes,
            temporaryFileBasename: url.lastPathComponent
        )
        let session = URLSession(configuration: configuration, delegate: downloader, delegateQueue: nil)
        defer {
            session.finishTasksAndInvalidate()
        }

        let (downloadedURL, response) = try await downloader.download(from: url, using: session)
        do {
            try checkStatus(of: response, for: url)
            guard try ModelDownloadSupport.sha256Hex(of: downloadedURL) == sha256 else {
                throw ModelError.checksumMismatch(name)
            }
            return downloadedURL
        } catch {
            try? FileManager.default.removeItem(at: downloadedURL)
            throw error
        }
    }

    private nonisolated static func checkStatus(of response: URLResponse, for url: URL) throws {
        guard let http = response as? HTTPURLResponse else {
            throw ModelError.invalidResponse
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw ModelError.httpStatus(http.statusCode, host: (http.url ?? url).host() ?? url.absoluteString)
        }
    }

    /// A failure of the host or the network path to it, which includes wrong bytes from a
    /// filter between the Mac and the host. An offline Mac, a cancel and a local file
    /// error are not host failures: the fallback host cannot help with them.
    private nonisolated static func isHostFailure(_ error: Error) -> Bool {
        switch error {
        case ModelError.httpStatus, ModelError.checksumMismatch:
            return true
        default:
            break
        }
        guard let urlError = error as? URLError else {
            return false
        }
        switch urlError.code {
        case .cancelled, .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive,
             .cannotCreateFile, .cannotOpenFile, .cannotCloseFile, .cannotWriteToFile, .cannotRemoveFile, .cannotMoveFile:
            return false
        default:
            return true
        }
    }

    static func validateInstall(_ entry: ASRModelCatalogEntry, at modelDirectory: URL) throws {
        let missingPaths = entry.manifest.requiredRelativePaths.filter {
            !FileManager.default.fileExists(atPath: modelDirectory.appendingPathComponent($0).path)
        }

        guard missingPaths.isEmpty else {
            throw ModelError.extractFailed("missing required files: \(missingPaths.joined(separator: ", "))")
        }
    }

    private static func replaceInstalledModel(at liveModelDirectory: URL, with stagedModelDirectory: URL) throws {
        let fileManager = FileManager.default
        let backupDirectory = liveModelDirectory
            .deletingLastPathComponent()
            .appendingPathComponent(".\(liveModelDirectory.lastPathComponent)-backup-\(UUID().uuidString)", isDirectory: true)
        let hadExistingInstall = fileManager.fileExists(atPath: liveModelDirectory.path)

        do {
            if hadExistingInstall {
                try fileManager.moveItem(at: liveModelDirectory, to: backupDirectory)
            }

            try fileManager.moveItem(at: stagedModelDirectory, to: liveModelDirectory)

            if hadExistingInstall, fileManager.fileExists(atPath: backupDirectory.path) {
                try? fileManager.removeItem(at: backupDirectory)
            }
        } catch {
            if hadExistingInstall,
               !fileManager.fileExists(atPath: liveModelDirectory.path),
               fileManager.fileExists(atPath: backupDirectory.path) {
                try fileManager.moveItem(at: backupDirectory, to: liveModelDirectory)
            }

            throw error
        }
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progressBlock: @Sendable (Double) -> Void
    private let fallbackExpectedSizeBytes: Int64
    private let temporaryFileBasename: String
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var downloadedFileURL: URL?
    private var downloadResponse: URLResponse?
    private var hasResumed = false
    /// Guarded by `taskLock`: the cancellation handler runs on an arbitrary
    /// thread while delegate callbacks land on the session's queue.
    private let taskLock = NSLock()
    private var activeTask: URLSessionDownloadTask?

    init(
        progress: @escaping @Sendable (Double) -> Void,
        fallbackExpectedSizeBytes: Int64,
        temporaryFileBasename: String
    ) {
        progressBlock = progress
        self.fallbackExpectedSizeBytes = fallbackExpectedSizeBytes
        self.temporaryFileBasename = temporaryFileBasename
    }

    func download(from url: URL, using session: URLSession) async throws -> (URL, URLResponse) {
        // Cooperative cancellation: cancelling the surrounding Task cancels the
        // URLSession task, which completes with NSURLErrorCancelled and resumes
        // the continuation with that error.
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let task = session.downloadTask(with: url)
                self.taskLock.lock()
                self.activeTask = task
                self.taskLock.unlock()

                if Task.isCancelled {
                    task.cancel()
                } else {
                    task.resume()
                }
            }
        }, onCancel: {
            taskLock.lock()
            let task = activeTask
            taskLock.unlock()
            task?.cancel()
        })
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let value = ModelDownloadProgressEstimator.estimate(
            totalBytesWritten: totalBytesWritten,
            totalBytesExpectedToWrite: totalBytesExpectedToWrite,
            responseExpectedLength: downloadTask.response?.expectedContentLength,
            fallbackExpectedSize: fallbackExpectedSizeBytes
        ) else {
            return
        }
        progressBlock(value)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        do {
            let fileManager = FileManager.default
            let persistedURL = fileManager.temporaryDirectory
                .appendingPathComponent("\(temporaryFileBasename)-\(UUID().uuidString)", isDirectory: false)
                .appendingPathExtension("tar.bz2")
            if fileManager.fileExists(atPath: persistedURL.path) {
                try fileManager.removeItem(at: persistedURL)
            }
            try fileManager.moveItem(at: location, to: persistedURL)
            downloadedFileURL = persistedURL
            downloadResponse = downloadTask.response
        } catch {
            resume(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            resume(with: .failure(error))
            return
        }

        guard let downloadedFileURL, let downloadResponse else {
            resume(with: .failure(ModelManager.ModelError.invalidResponse))
            return
        }

        resume(with: .success((downloadedFileURL, downloadResponse)))
    }

    private func resume(with result: Result<(URL, URLResponse), Error>) {
        guard !hasResumed else {
            return
        }
        hasResumed = true
        continuation?.resume(with: result)
        continuation = nil
    }
}

/// One progress value for a download of several files, where a file can arrive as
/// parts at the same time.
nonisolated private final class DownloadProgressTracker: Sendable {
    private struct State {
        var finishedBytes: Int64 = 0
        var bytesBySlot: [Int: Int64] = [:]
    }

    private let totalBytes: Int64
    private let report: @Sendable (Double) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(totalBytes: Int64, report: @escaping @Sendable (Double) -> Void) {
        self.totalBytes = totalBytes
        self.report = report
    }

    /// `slot` is the part of the current file that `bytes` were written for.
    func update(slot: Int, bytes: Int64) {
        change { $0.bytesBySlot[slot] = bytes }
    }

    /// The current file starts again from zero bytes.
    func restartFile() {
        change { $0.bytesBySlot = [:] }
    }

    func finishFile(bytes: Int64) {
        change { state in
            state.bytesBySlot = [:]
            state.finishedBytes += bytes
        }
    }

    /// Reports under the lock, so that parts written at the same time report in order.
    private func change(_ body: (inout State) -> Void) {
        state.withLock { state in
            body(&state)
            guard totalBytes > 0 else {
                return
            }
            let written = state.finishedBytes + state.bytesBySlot.values.reduce(0, +)
            report(min(max(Double(written) / Double(totalBytes), 0), 1))
        }
    }
}
