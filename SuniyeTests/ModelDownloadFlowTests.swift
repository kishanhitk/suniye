import CryptoKit
import os
import XCTest
@testable import Suniye

/// Downloads of the speech models and the local model, with the download server
/// stubbed, and the model a launch starts with.
@MainActor
final class ModelDownloadFlowTests: XCTestCase {
    func testALaunchWithoutTheChosenModelsFilesStartsWithAnInstalledModel() async throws {
        var general = GeneralSettings(onboardingProgress: .finished)
        general.selectedASRModelID = .cohereTranscribe2
        let app = try FlowApp(self, general: general, chosenModelInstalled: false)

        await app.launch()

        XCTAssertEqual(app.appState.selectedASRModelID, .parakeetV3)
        XCTAssertEqual(app.stubEngine.loadedConfigs.last?.modelID, .parakeetV3)
        XCTAssertEqual(GeneralSettingsStore(userDefaults: app.defaults).load().selectedASRModelID, .parakeetV3)
        await app.dictate(saying: "Still works.")
        XCTAssertEqual(app.focusedApp.text, "Still works.")
    }

    func testADownloadedModelIsInstalledChosenAndUsedForDictation() async throws {
        let app = try FlowApp(self)
        await app.launch()
        let entry = ASRModelCatalog.entry(for: .senseVoice)
        guard case let .archive(archiveURL) = entry.downloadSource else {
            return XCTFail("SenseVoice downloads as one archive")
        }
        StubURLProtocol.serve([archiveURL: .init(body: try Self.archive(of: entry, in: app.root))])

        app.appState.downloadASRModel(.senseVoice, autoSelect: true)
        await waitUntil(timeout: 10) { app.appState.activeASRModelOperationID == nil }

        XCTAssertTrue(app.appState.isASRModelDownloaded(.senseVoice))
        XCTAssertEqual(app.appState.selectedASRModelID, .senseVoice)
        XCTAssertEqual(app.stubEngine.loadedConfigs.last?.modelID, .senseVoice)
        XCTAssertEqual(GeneralSettingsStore(userDefaults: app.defaults).load().selectedASRModelID, .senseVoice)
        await app.dictate(saying: "Hello from SenseVoice.")
        XCTAssertEqual(app.focusedApp.text, "Hello from SenseVoice.")
    }

    func testADownloadWithWrongBytesInstallsNothingAndKeepsTheModelInUse() async throws {
        let app = try FlowApp(self)
        await app.launch()
        StubURLProtocol.handler = { request in
            let body = Data("not the model".utf8)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": "\(body.count)"])!
            return (response, body)
        }

        app.appState.downloadASRModel(.cohereTranscribe2, autoSelect: true)
        await waitUntil(timeout: 10) { app.appState.activeASRModelOperationID == nil }

        XCTAssertFalse(app.appState.isASRModelDownloaded(.cohereTranscribe2))
        XCTAssertEqual(app.appState.lastFailedASRModelID, .cohereTranscribe2)
        XCTAssertEqual(app.appState.selectedASRModelID, .parakeetV3)
        XCTAssertEqual(app.appState.phase, .ready)
        await app.dictate(saying: "Still works.")
        XCTAssertEqual(app.focusedApp.text, "Still works.")
    }

    func testWhenTheBucketFailsTheModelComesFromGitHubInParts() async throws {
        let failures: [String: StubURLProtocol.Response] = [
            "HTTP 403": .init(statusCode: 403),
            "timeout": .init(error: URLError(.timedOut)),
            "a filter's page": .init(body: Data("<html>Blocked</html>".utf8))
        ]
        for (failure, response) in failures {
            let model = TwoHostModel()
            let app = try FlowApp(self, modelCatalog: model.catalog)
            await app.launch()
            var responses = model.fallbackResponses
            for url in model.primaryURLs {
                responses[url] = response
            }
            let requests = Self.recordRequests(serving: responses)

            app.appState.downloadASRModel(.cohereTranscribe2, autoSelect: true)
            await waitUntil(timeout: 10) { app.appState.activeASRModelOperationID == nil }

            XCTAssertTrue(app.appState.isASRModelDownloaded(.cohereTranscribe2), failure)
            XCTAssertEqual(app.appState.selectedASRModelID, .cohereTranscribe2, failure)
            let directory = try app.modelDirectory(for: .cohereTranscribe2)
            for (path, contents) in model.files {
                XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(path)), contents, "\(failure): \(path)")
            }
            XCTAssertEqual(requests.withLock { $0.filter { $0.host() == TwoHostModel.primaryHost.host() } }, [model.primaryURLs[0]], failure)
            XCTAssertEqual(Set(requests.withLock { $0.filter { $0.host() == TwoHostModel.fallbackHost.host() } }), Set(model.fallbackResponses.keys), failure)
            await app.dictate(saying: "Hello from the fallback host.")
            XCTAssertEqual(app.focusedApp.text, "Hello from the fallback host.", failure)
        }
    }

    func testAWrongPartFromGitHubInstallsNothingAndKeepsTheModelInUse() async throws {
        let model = TwoHostModel()
        let app = try FlowApp(self, modelCatalog: model.catalog)
        await app.launch()
        var responses = model.fallbackResponses
        for url in model.primaryURLs {
            responses[url] = .init(statusCode: 403)
        }
        let lastPart = try XCTUnwrap(responses.keys.first { $0.lastPathComponent.hasSuffix(".part1") })
        responses[lastPart] = .init(body: Data("not this part".utf8))
        StubURLProtocol.serve(responses)

        app.appState.downloadASRModel(.cohereTranscribe2, autoSelect: true)
        await waitUntil(timeout: 10) { app.appState.activeASRModelOperationID == nil }

        XCTAssertFalse(app.appState.isASRModelDownloaded(.cohereTranscribe2))
        XCTAssertEqual(app.appState.lastFailedASRModelID, .cohereTranscribe2)
        XCTAssertEqual(app.appState.selectedASRModelID, .parakeetV3)
        await app.dictate(saying: "Still works.")
        XCTAssertEqual(app.focusedApp.text, "Still works.")
    }

    func testAnOfflineMacDoesNotTryTheFallbackHost() async throws {
        let model = TwoHostModel()
        let app = try FlowApp(self, modelCatalog: model.catalog)
        await app.launch()
        var responses = model.fallbackResponses
        for url in model.primaryURLs {
            responses[url] = .init(error: URLError(.notConnectedToInternet))
        }
        let requests = Self.recordRequests(serving: responses)

        app.appState.downloadASRModel(.cohereTranscribe2, autoSelect: true)
        await waitUntil(timeout: 10) { app.appState.activeASRModelOperationID == nil }

        XCTAssertFalse(app.appState.isASRModelDownloaded(.cohereTranscribe2))
        XCTAssertEqual(app.appState.lastFailedASRModelID, .cohereTranscribe2)
        XCTAssertEqual(app.appState.selectedASRModelID, .parakeetV3)
        XCTAssertEqual(requests.withLock { $0 }, [model.primaryURLs[0]])
        await app.dictate(saying: "Still works.")
        XCTAssertEqual(app.focusedApp.text, "Still works.")
    }

    func testAFailedDownloadOfTheLocalModelGivesItsCauseAndACancelIsNoFailure() async throws {
        let app = try FlowApp(self)
        await app.launch()
        let modelURL = app.appState.localGemmaModelEntry.downloadURL
        StubURLProtocol.serve([modelURL: .init(statusCode: 504)])

        app.appState.startLocalGemmaDownload()
        await waitUntil(timeout: 10) { !app.appState.localGemmaInstallState.isActive }
        XCTAssertEqual(app.appState.localGemmaInstallState, .failed("Model download returned HTTP 504."))

        app.appState.startLocalGemmaDownload()
        app.appState.cancelLocalGemmaDownload()
        await waitUntil(timeout: 10) { !app.appState.localGemmaInstallState.isActive }
        XCTAssertEqual(app.appState.localGemmaInstallState, .notInstalled)
    }

    private static func recordRequests(serving responses: [URL: StubURLProtocol.Response]) -> OSAllocatedUnfairLock<[URL]> {
        let requests = OSAllocatedUnfairLock(initialState: [URL]())
        StubURLProtocol.serve(responses)
        let serve = StubURLProtocol.handler
        StubURLProtocol.handler = { request in
            requests.withLock { $0.append(request.url!) }
            return try XCTUnwrap(serve)(request)
        }
        return requests
    }

    private static func archive(of entry: ASRModelCatalogEntry, in root: URL) throws -> Data {
        let staging = root.appendingPathComponent("archive-\(UUID().uuidString)", isDirectory: true)
        let model = staging.appendingPathComponent(entry.directoryName, isDirectory: true)
        for path in entry.manifest.requiredRelativePaths {
            let file = model.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("model".utf8).write(to: file)
        }
        let archive = staging.appendingPathComponent("model.tar.bz2")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-cjf", archive.path, "-C", staging.path, entry.directoryName]
        try tar.run()
        tar.waitUntilExit()
        XCTAssertEqual(tar.terminationStatus, 0)
        return try Data(contentsOf: archive)
    }
}

/// Cohere Transcribe 2 with small files. The primary host holds each file whole. The
/// fallback host holds the last file in two parts and every other file whole.
private struct TwoHostModel {
    static let primaryHost = URL(string: "https://models.suniye.test/release")!
    static let fallbackHost = URL(string: "https://github.suniye.test/release")!

    let catalog: [ASRModelCatalogEntry]
    let files: [String: Data]
    let primaryURLs: [URL]
    let fallbackResponses: [URL: StubURLProtocol.Response]

    init() {
        let real = ASRModelCatalog.entry(for: .cohereTranscribe2)
        var seen = Set<String>()
        let paths = real.manifest.requiredRelativePaths.filter { seen.insert($0).inserted }

        var files: [String: Data] = [:]
        var remoteFiles: [ASRModelRemoteFile] = []
        var fallbackResponses: [URL: StubURLProtocol.Response] = [:]
        for (index, path) in paths.enumerated() {
            let contents = Data(String(repeating: "\(path) ", count: 200).utf8)
            files[path] = contents
            let pieces = index == paths.count - 1
                ? [contents.prefix(contents.count / 2), contents.suffix(from: contents.count / 2)]
                : [contents]
            let parts = pieces.enumerated().map { number, piece in
                let name = pieces.count == 1 ? path : "\(path).part\(number)"
                let url = Self.fallbackHost.appendingPathComponent(name)
                fallbackResponses[url] = .init(body: Data(piece))
                return ASRModelFilePart(url: url, sizeBytes: Int64(piece.count), sha256: Self.sha256(Data(piece)))
            }
            remoteFiles.append(ASRModelRemoteFile(
                remoteURL: Self.primaryHost.appendingPathComponent(path),
                destinationRelativePath: path,
                expectedSizeBytes: Int64(contents.count),
                sha256: Self.sha256(contents),
                fallbackParts: parts
            ))
        }

        let entry = ASRModelCatalogEntry(
            id: real.id,
            displayName: real.displayName,
            description: real.description,
            family: real.family,
            badges: real.badges,
            languageSummary: real.languageSummary,
            speedLabel: real.speedLabel,
            qualityLabel: real.qualityLabel,
            estimatedSizeBytes: real.estimatedSizeBytes,
            downloadSource: .remoteFiles(remoteFiles),
            directoryName: real.directoryName,
            recognizerModelType: real.recognizerModelType,
            languageHint: real.languageHint,
            taskHint: real.taskHint,
            useInverseTextNormalization: real.useInverseTextNormalization,
            manifest: real.manifest
        )
        catalog = ASRModelCatalog.entries.map { $0.id == entry.id ? entry : $0 }
        self.files = files
        primaryURLs = remoteFiles.map(\.remoteURL)
        self.fallbackResponses = fallbackResponses
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
