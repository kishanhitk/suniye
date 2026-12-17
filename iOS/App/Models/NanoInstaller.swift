import CoreML
import Foundation
import Network
import SuniyeAnalytics
import os

/// Downloads the Core ML Nano release into the shared container, checks each file against the
/// size and SHA-256 in the build, compiles the two models, and then makes the release visible to
/// the keyboard. A background session downloads on Wi-Fi only, also while the app is suspended.
@Observable
final class NanoInstaller {
    enum State: Equatable {
        case downloading(Double)
        case paused(Double, Pause)
        case preparing
        case ready
        case failed(Failure)
    }

    /// The download runs only on Wi-Fi that is not a hotspot, and not in Low Data Mode.
    enum Pause: Equatable {
        case noWiFi
        case lowDataMode
    }

    enum Failure: Equatable {
        /// The download and the compile need this many more bytes of free storage.
        case storage(Int64)
        case download
        /// The compile, or a file operation around it.
        case install
    }

    static let sessionIdentifier = "\(BuildIdentity.appBundleIdentifier).nano"
    private nonisolated static let log = Logger(category: "nano-install")

    private(set) var state: State {
        didSet { reportOutcome() }
    }

    private enum FileState: Equatable {
        case missing
        case downloading(task: Int, bytes: Int64)
        case stored
    }

    private let release = NanoRelease.current
    private let store: NanoStore
    @ObservationIgnored private let analytics: any Analytics
    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private var pause: Pause?
    /// By file index. Events of a task that a file does not hold change only the resume data.
    @ObservationIgnored private var files: [FileState] = []
    @ObservationIgnored private var eventWaiters: [CheckedContinuation<Void, Never>] = []
    /// The session gave all of its events before the wake that they belong to asked for them.
    @ObservationIgnored private var eventsFinished = false

    init(store: NanoStore, analytics: any Analytics) {
        self.store = store
        self.analytics = analytics
        state = store.isReady(release) ? .ready : .downloading(0)
        files = filesOnDisk()
        network.pathUpdateHandler = { @Sendable [weak self] path in
            let pause: Pause? = if path.status != .satisfied || path.isExpensive {
                .noWiFi
            } else if path.isConstrained {
                .lowDataMode
            } else {
                nil
            }
            Task { @MainActor in self?.networkChanged(pause) }
        }
        network.start(queue: DispatchQueue(label: "dev.suniye.ios.nano-network"))
    }

    /// Starts the files that are missing and not already downloading. Safe to call again: after a
    /// failure, at each launch, and when the app comes to the front.
    func start() async {
        removeOtherFolders()
        if store.isReady(release) {
            state = .ready
            return
        }
        guard state != .preparing else { return }
        if case .failed = state {
            state = .downloading(0)
        }
        do {
            try FileManager.default.createDirectory(at: store.models, withIntermediateDirectories: true)
            var models = store.models
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try models.setResourceValues(values)
        } catch {
            Self.log.error("The models folder is not ready: \(error, privacy: .public)")
            state = .failed(.install)
            return
        }
        let session = openSession()
        for task in await session.allTasks {
            guard let index = release.fileIndex(of: task) else {
                task.cancel()
                continue
            }
            if files[index] == .missing, task.state == .running || task.state == .suspended {
                files[index] = .downloading(task: task.taskIdentifier, bytes: task.countOfBytesReceived)
            }
        }
        let shortfall = storageNeeded() - availableStorage()
        guard shortfall <= 0 else {
            state = .failed(.storage(shortfall))
            return
        }
        if files.allSatisfy({ $0 == .stored }) {
            reportStart()
            await prepare()
            return
        }
        let missing = files.indices.filter { files[$0] == .missing }
        for index in missing {
            let task = resumeData(for: index).map(session.downloadTask(withResumeData:))
                ?? session.downloadTask(with: release.url.appending(path: release.files[index].path))
            task.taskDescription = release.taskDescription(of: index)
            files[index] = .downloading(task: task.taskIdentifier, bytes: 0)
            task.resume()
        }
        if !missing.isEmpty {
            reportStart()
        }
        showProgress()
    }

    /// The system woke the app for the session's events. Returns when the session has given them all.
    func handleBackgroundEvents() async {
        guard !eventsFinished else {
            eventsFinished = false
            return
        }
        await withCheckedContinuation { continuation in
            eventWaiters.append(continuation)
            _ = openSession()
        }
    }

    private func openSession() -> URLSession {
        if let session { return session }
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.allowsCellularAccess = false
        configuration.allowsExpensiveNetworkAccess = false
        configuration.allowsConstrainedNetworkAccess = false
        configuration.sessionSendsLaunchEvents = true
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let delegate = NanoDownloadDelegate(release: release, folder: store.partialFolder(of: release)) { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: queue)
        self.session = session
        return session
    }

    private func handle(_ event: NanoDownloadDelegate.Event) {
        switch event {
        case .received(let index, let task, let bytes):
            guard case .downloading(task, _) = files[index] else { return }
            files[index] = .downloading(task: task, bytes: bytes)
            showProgress()
        case .stored(let index):
            files[index] = .stored
            try? FileManager.default.removeItem(at: resumeDataFile(for: index))
            if files.allSatisfy({ $0 == .stored }) {
                Task { await prepare() }
            } else {
                showProgress()
                reportOutcome()
            }
        case .failed(let index, let task, let resumeData):
            keep(resumeData, for: index)
            guard case .downloading(task, _) = files[index] else { return }
            files[index] = .missing
            Self.log.error("Download of \(self.release.files[index].path, privacy: .public) failed")
            state = .failed(.download)
        case .finishedEvents:
            eventsFinished = eventWaiters.isEmpty
            let waiters = eventWaiters
            eventWaiters = []
            waiters.forEach { $0.resume() }
        }
    }

    private static let downloadStartedKey = "nanoDownloadStarted"

    /// When the download that the next outcome event reports began. The app defaults keep it,
    /// because a download goes on after iOS ends the process that started it.
    private var downloadStarted: Date? {
        get { UserDefaults.standard.object(forKey: Self.downloadStartedKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: Self.downloadStartedKey) }
    }

    /// Sends `started` when no download is open: the first download, or a retry after an outcome
    /// ended the download before it.
    private func reportStart() {
        guard downloadStarted == nil else { return }
        downloadStarted = .now
        analytics.track(.modelDownload(kind: .asr, model: .nanoModel, outcome: .started, durationMs: nil))
    }

    /// One outcome event for each download that sent `started`, when that download ends: the
    /// release is ready, or it failed and no file still downloads. A failure before any download
    /// began, such as too little storage, sends none: `start()` meets it again each time the app
    /// comes to the front.
    private func reportOutcome() {
        let outcome: ModelDownloadOutcome
        switch state {
        case .failed:
            guard !files.contains(where: { if case .downloading = $0 { true } else { false } }) else { return }
            outcome = .failed
        case .ready: outcome = .completed
        case .downloading, .paused, .preparing: return
        }
        guard let started = downloadStarted else { return }
        downloadStarted = nil
        let duration = Int(Date.now.timeIntervalSince(started) * 1000)
        analytics.track(.modelDownload(kind: .asr, model: .nanoModel, outcome: outcome, durationMs: duration))
    }

    private func networkChanged(_ pause: Pause?) {
        self.pause = pause
        showProgress()
    }

    private func showProgress() {
        switch state {
        case .downloading, .paused: break
        case .preparing, .ready, .failed: return
        }
        let done = files.indices.reduce(Int64(0)) { total, index in
            switch files[index] {
            case .missing: total
            case .downloading(_, let bytes): total + bytes
            case .stored: total + release.files[index].bytes
            }
        }
        let fraction = Double(done) / Double(release.bytes)
        state = if let pause { .paused(fraction, pause) } else { .downloading(fraction) }
    }

    /// Compiles the models, writes the vocabulary, and moves the folder to its final name. Each
    /// step is skipped when it is already done, so a prepare that the system stopped can run again.
    private func prepare() async {
        guard state != .preparing, state != .ready else { return }
        let shortfall = storageNeeded() - availableStorage()
        guard shortfall <= 0 else {
            state = .failed(.storage(shortfall))
            return
        }
        state = .preparing
        do {
            try await Self.prepare(store.partialFolder(of: release), into: store.folder(of: release))
            try? FileManager.default.removeItem(at: Self.resumeDataFolder)
            state = .ready
        } catch {
            Self.log.error("Preparing the speech model failed: \(error, privacy: .public)")
            state = .failed(.install)
        }
    }

    @concurrent private nonisolated static func prepare(_ partial: URL, into folder: URL) async throws {
        let files = FileManager.default
        let compiled = NanoStore.compiledFolder(in: partial)
        try files.createDirectory(at: compiled, withIntermediateDirectories: true)
        for name in NanoStore.modelNames {
            let target = NanoStore.compiledModel(name, in: compiled)
            if !files.fileExists(atPath: target.path(percentEncoded: false)) {
                let result = try await MLModel.compileModel(at: NanoStore.package(name, in: partial))
                try files.moveItem(at: result, to: target)
            }
        }
        try NanoStore.writeTokens(from: partial.appending(path: "tokenizer.json"), to: partial.appending(path: NanoStore.tokensFile))
        for name in NanoStore.modelNames {
            let package = NanoStore.package(name, in: partial)
            if files.fileExists(atPath: package.path(percentEncoded: false)) {
                try files.removeItem(at: package)
            }
        }
        // The rename is the step that makes the release visible: the keyboard reads only `folder`.
        try Data().write(to: partial.appending(path: NanoStore.readyMarker))
        try files.moveItem(at: partial, to: folder)
    }

    /// A file is stored when it is in place, or when it is part of a model package that is
    /// already compiled.
    private func filesOnDisk() -> [FileState] {
        let partial = store.partialFolder(of: release)
        return release.files.map { file in
            let inPlace = FileManager.default.fileExists(atPath: partial.appending(path: file.path).path(percentEncoded: false))
            let compiled = package(of: file.path).map(isCompiled) ?? false
            return inPlace || compiled ? .stored : .missing
        }
    }

    /// The model package that holds the file at `path`, if any.
    private func package(of path: String) -> String? {
        let partial = store.partialFolder(of: release)
        let file = partial.appending(path: path).path(percentEncoded: false)
        return NanoStore.modelNames.first { file.hasPrefix(NanoStore.package($0, in: partial).path(percentEncoded: false)) }
    }

    /// Removes what older builds left in the models folder, and the partial folder of a release
    /// that is ready.
    private func removeOtherFolders() {
        var keep = [store.folder(of: release).lastPathComponent]
        if !store.isReady(release) {
            keep.append(store.partialFolder(of: release).lastPathComponent)
        }
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: store.models.path(percentEncoded: false)) else { return }
        for name in names where !keep.contains(name) {
            do {
                try files.removeItem(at: store.models.appending(path: name))
                Self.log.notice("Removed \(name, privacy: .public) from the models folder")
            } catch {
                Self.log.error("\(name, privacy: .public) was not removed: \(error, privacy: .public)")
            }
        }
    }

    private func isCompiled(_ package: String) -> Bool {
        let model = NanoStore.compiledModel(package, in: NanoStore.compiledFolder(in: store.partialFolder(of: release)))
        return FileManager.default.fileExists(atPath: model.path(percentEncoded: false))
    }

    /// The bytes still to download, and room for the compiled copies of the packages not yet compiled.
    private func storageNeeded() -> Int64 {
        release.files.indices.reduce(0) { total, index in
            let file = release.files[index]
            let toDownload: Int64 = switch files[index] {
            case .missing: file.bytes
            case .downloading(_, let bytes): file.bytes - bytes
            case .stored: 0
            }
            let toCompile = package(of: file.path).map { isCompiled($0) ? 0 : file.bytes } ?? 0
            return total + toDownload + toCompile
        }
    }

    private func availableStorage() -> Int64 {
        let values = try? store.models.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? .max
    }

    private static let resumeDataFolder = URL.cachesDirectory.appending(path: "NanoResumeData", directoryHint: .isDirectory)

    private func resumeDataFile(for index: Int) -> URL {
        Self.resumeDataFolder.appending(path: "\(release.id)-\(index)")
    }

    private func resumeData(for index: Int) -> Data? {
        try? Data(contentsOf: resumeDataFile(for: index))
    }

    /// The last failure of a file decides where its next download starts: at its resume data, or
    /// at the first byte when it gave none. A task of an earlier launch also counts.
    private func keep(_ resumeData: Data?, for index: Int) {
        let file = resumeDataFile(for: index)
        guard let resumeData else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        do {
            try FileManager.default.createDirectory(at: Self.resumeDataFolder, withIntermediateDirectories: true)
            try resumeData.write(to: file)
        } catch {
            Self.log.error("No resume data for \(self.release.files[index].path, privacy: .public): \(error, privacy: .public)")
        }
    }
}

extension NanoInstaller.Failure {
    /// The button that runs the installer again.
    var retry: LocalizedStringResource {
        self == .download ? "Retry download" : "Try again"
    }
}

/// Only the app downloads and prepares releases.
private nonisolated extension NanoStore {
    static let modelNames = [encoderName, decoderName]

    /// The model package `name` in a release folder, from its download until its compile.
    static func package(_ name: String, in release: URL) -> URL {
        release.appending(path: name + ".mlpackage", directoryHint: .isDirectory)
    }

    /// Where the app downloads and prepares a release before it moves it to `folder(of:)`.
    func partialFolder(of release: NanoRelease) -> URL {
        models.appending(path: release.id + ".partial", directoryHint: .isDirectory)
    }

    /// Writes `tokens.txt` for `CohereVocabulary` from a release's `tokenizer.json`: one
    /// `piece id` line for each piece.
    static func writeTokens(from tokenizer: URL, to target: URL) throws {
        struct Tokenizer: Decodable {
            struct Model: Decodable {
                let vocab: [String: Int]
            }

            let model: Model
        }
        let vocabulary = try JSONDecoder().decode(Tokenizer.self, from: Data(contentsOf: tokenizer)).model.vocab
        let lines = vocabulary.sorted { $0.value < $1.value }.map { "\($0.key) \($0.value)\n" }
        try lines.joined().write(to: target, atomically: true, encoding: .utf8)
    }
}

/// A download task names its release and file, so that a task of another release is never taken
/// for a file of this one.
private nonisolated extension NanoRelease {
    func taskDescription(of index: Int) -> String {
        "\(id)/\(index)"
    }

    func fileIndex(of task: URLSessionTask) -> Int? {
        guard let description = task.taskDescription, description.hasPrefix(id + "/"),
              let index = Int(description.dropFirst(id.count + 1)), files.indices.contains(index)
        else { return nil }
        return index
    }
}

/// Runs on the session's serial queue. A finished file is checked and moved into place before the
/// callback returns, because the session deletes the temporary file after it.
private nonisolated final class NanoDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    enum Event: Sendable {
        case received(index: Int, task: Int, bytes: Int64)
        case stored(index: Int)
        case failed(index: Int, task: Int, resumeData: Data?)
        case finishedEvents
    }

    private static let log = Logger(category: "nano-install")

    private let release: NanoRelease
    private let folder: URL
    private let onEvent: @Sendable (Event) -> Void

    init(release: NanoRelease, folder: URL, onEvent: @escaping @Sendable (Event) -> Void) {
        self.release = release
        self.folder = folder
        self.onEvent = onEvent
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let index = release.fileIndex(of: downloadTask) else { return }
        onEvent(.received(index: index, task: downloadTask.taskIdentifier, bytes: totalBytesWritten))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let index = release.fileIndex(of: downloadTask) else { return }
        let file = release.files[index]
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(status), Self.matches(location, file) else {
            Self.log.error("\(file.path, privacy: .public) failed its check (HTTP \(status))")
            onEvent(.failed(index: index, task: downloadTask.taskIdentifier, resumeData: nil))
            return
        }
        let target = folder.appending(path: file.path)
        let files = FileManager.default
        do {
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if files.fileExists(atPath: target.path(percentEncoded: false)) {
                try files.removeItem(at: target)
            }
            try files.moveItem(at: location, to: target)
            onEvent(.stored(index: index))
        } catch {
            Self.log.error("\(file.path, privacy: .public) could not be stored: \(error, privacy: .public)")
            onEvent(.failed(index: index, task: downloadTask.taskIdentifier, resumeData: nil))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error, let index = release.fileIndex(of: task) else { return }
        let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        onEvent(.failed(index: index, task: task.taskIdentifier, resumeData: resumeData))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        onEvent(.finishedEvents)
    }

    /// Checks the size first, so that a wrong file is not hashed.
    private static func matches(_ location: URL, _ file: NanoRelease.File) -> Bool {
        guard let size = try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize, Int64(size) == file.bytes else { return false }
        return (try? ModelDownloadSupport.sha256Hex(of: location)) == file.sha256
    }
}
