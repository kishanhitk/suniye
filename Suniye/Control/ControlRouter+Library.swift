import AppKit
import Foundation
import SuniyeControl

// Dictation history, Magic Format prompts, vocabulary and summary templates.
extension ControlRouter {
    // MARK: - History

    func listHistory(_ params: ListParams) throws -> HistoryListResult {
        var results = appState.library.results
        if let since = params.since {
            results = results.filter { $0.createdAt >= since }
        }
        if let app = params.app {
            results = results.filter { $0.appBundleID == app }
        }
        if params.all != true {
            results = Array(results.prefix(try Self.limit(params.limit)))
        }
        return HistoryListResult(dictations: results.map(Self.dictationItem))
    }

    func showHistory(_ params: IDParams) throws -> DictationDetail {
        let result = try Self.resolve(params.id, in: appState.library.results, newestWord: "last", noun: "dictation", id: \.id)
        return DictationDetail(
            id: Self.idText(result.id),
            createdAt: result.createdAt,
            text: result.text,
            rawText: result.rawText,
            words: result.wordCount,
            durationSeconds: result.durationSeconds,
            app: result.appBundleID,
            polished: result.wasLLMPolished
        )
    }

    /// The same match as the search field of the history.
    func searchHistory(_ params: SearchParams) throws -> HistoryListResult {
        guard !params.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ControlError(.invalidValue, "Give the text to search for.")
        }
        let found = TranscriptBrowser.filter(appState.library.results, searchText: params.text)
        return HistoryListResult(dictations: found.prefix(try Self.limit(params.limit)).map(Self.dictationItem))
    }

    private static func dictationItem(_ result: RecentResult) -> DictationItem {
        DictationItem(
            id: idText(result.id),
            createdAt: result.createdAt,
            words: result.wordCount,
            durationSeconds: result.durationSeconds,
            app: result.appBundleID,
            polished: result.wasLLMPolished,
            preview: String(result.text.prefix(DictationItem.previewCharacters))
        )
    }

    // MARK: - Prompts

    private enum PromptTarget {
        case engine(MagicFormatEngine)
        case app(bundleID: String)
    }

    func listPrompts() -> PromptsListResult {
        let active = appState.activeMagicFormatEngine
        let engines = MagicFormatEngine.allCases.map { engine in
            PromptItem(
                target: Self.targetName(engine),
                appName: nil,
                active: appState.llmEnabled && engine == active,
                edited: appState.llmSettings[keyPath: engine.promptKeyPath] != engine.defaultPrompt
            )
        }
        let apps = appState.llmAppPromptBindings.map { binding in
            PromptItem(target: "app:\(binding.bundleID)", appName: binding.appDisplayName, active: appState.llmEnabled, edited: !binding.prompt.isEmpty)
        }
        return PromptsListResult(prompts: engines + apps)
    }

    func showPrompt(_ params: PromptShowParams) throws -> PromptText {
        switch try Self.promptTarget(params.target) {
        case let .engine(engine):
            let text = params.shipped == true ? engine.defaultPrompt : appState.llmSettings[keyPath: engine.promptKeyPath]
            return PromptText(target: Self.targetName(engine), text: text)
        case let .app(bundleID):
            let binding = try appBinding(bundleID)
            return PromptText(target: "app:\(binding.bundleID)", text: params.shipped == true ? "" : binding.prompt)
        }
    }

    /// The next Magic Format run uses the new text, with no relaunch.
    func setPrompt(_ params: PromptText) throws -> PromptState {
        switch try Self.promptTarget(params.target) {
        case let .engine(engine):
            guard !params.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ControlError(.invalidValue, "A Magic Format prompt cannot be empty. Use prompts reset for the shipped one.")
            }
            guard appState.setEnginePrompt(engine, text: params.text) else {
                throw ControlError(.saveFailed, "Suniye could not write the prompt file, so the prompt did not change.")
            }
            return PromptState(target: Self.targetName(engine), edited: params.text != engine.defaultPrompt)
        case let .app(bundleID):
            guard appState.setAppPrompt(bundleID: bundleID, appDisplayName: Self.appName(bundleID), text: params.text) else {
                throw ControlError(.saveFailed, "Suniye could not write the prompt file, so the prompt did not change.")
            }
            return PromptState(target: "app:\(bundleID)", edited: !params.text.isEmpty)
        }
    }

    /// An engine prompt goes back to the shipped text. An app's style is
    /// removed, as Remove in the app does; its file stays, as it does there.
    func resetPrompt(_ params: TargetParams) throws -> PromptState {
        switch try Self.promptTarget(params.target) {
        case let .engine(engine):
            guard appState.setEnginePrompt(engine, text: engine.defaultPrompt) else {
                throw ControlError(.saveFailed, "Suniye could not write the prompt file, so the prompt did not change.")
            }
            return PromptState(target: Self.targetName(engine), edited: false)
        case let .app(bundleID):
            let binding = try appBinding(bundleID)
            appState.removeAppPromptBinding(id: binding.id)
            return PromptState(target: "app:\(binding.bundleID)", edited: false)
        }
    }

    private func appBinding(_ bundleID: String) throws -> AppPromptBinding {
        guard let binding = appState.llmAppPromptBindings.first(where: { AppPromptResolver.matches($0.bundleID, bundleID) }) else {
            throw ControlError(.notFound, "No app-specific style for \(bundleID).")
        }
        return binding
    }

    private static func promptTarget(_ text: String) throws -> PromptTarget {
        if let engine = MagicFormatEngine.allCases.first(where: { targetName($0) == text }) {
            return .engine(engine)
        }
        if text.hasPrefix("app:"), let bundleID = AppPromptResolver.normalizedBundleID(String(text.dropFirst(4))) {
            guard AppPromptResolver.isFileSafe(bundleID) else {
                throw ControlError(.invalidValue, "\(bundleID) is not a bundle ID: use letters, digits, hyphens, underscores and periods.")
            }
            return .app(bundleID: bundleID)
        }
        throw ControlError(
            .invalidValue,
            "No prompt named \(text).",
            allowed: MagicFormatEngine.allCases.map(targetName) + ["app:<bundle id>"]
        )
    }

    private static func targetName(_ engine: MagicFormatEngine) -> String {
        switch engine {
        case .appleFoundationModels:
            return "apple"
        case .localGemma:
            return "local-gemma"
        case .openAICompatible:
            return "api"
        }
    }

    /// The app's name as Finder shows it, else the bundle ID.
    private static func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return bundleID
        }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    // MARK: - Vocabulary

    func vocabulary() -> VocabularyResult {
        VocabularyResult(words: appState.vocabularyTerms, learned: appState.autoLearnedVocabularyTerms)
    }

    func addVocabulary(_ params: WordsParams) throws -> VocabularyResult {
        for word in try Self.words(params) {
            appState.addVocabularyTerm(word)
        }
        return vocabulary()
    }

    /// Also drops a learned word of the same name, as the app does.
    func removeVocabulary(_ params: WordsParams) throws -> VocabularyResult {
        for word in try Self.words(params) {
            appState.removeVocabularyTerm(word)
        }
        return vocabulary()
    }

    private static func words(_ params: WordsParams) throws -> [String] {
        let words = params.words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !words.isEmpty else {
            throw ControlError(.invalidValue, "Give one or more words.")
        }
        return words
    }

    // MARK: - Templates

    /// Automatic first, as in the template menus.
    func listTemplates() async -> TemplatesListResult {
        let defaultID = meetings.settings.templateID
        let templates = await meetings.templates.templates()
        let automatic = TemplateItem(
            id: MeetingTemplate.automaticID,
            name: MeetingTemplate.automaticName,
            builtIn: true,
            edited: false,
            isDefault: defaultID == MeetingTemplate.automaticID
        )
        return TemplatesListResult(templates: [automatic] + templates.map { template in
            TemplateItem(
                id: template.id,
                name: template.name,
                builtIn: template.isBuiltIn,
                edited: template.isBuiltIn && template != template.shipped,
                isDefault: template.id == defaultID
            )
        })
    }

    func showTemplate(_ params: IDParams) async throws -> TemplateDetail {
        try Self.checkHasSections(params.id)
        guard let template = await meetings.templates.templates().first(where: { $0.id == params.id }) else {
            throw ControlError(.notFound, "No template with the ID \(params.id).")
        }
        return TemplateDetail(id: template.id, name: template.name, sections: template.sections)
    }

    func setTemplate(_ params: TemplateSetParams) async throws -> TemplateDetail {
        try Self.checkHasSections(params.id)
        guard !params.sections.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ControlError(.invalidValue, "A template needs at least one section.")
        }
        let template: MeetingTemplate?
        do {
            template = try await meetings.templates.setSections(params.sections, of: params.id)
        } catch {
            throw ControlError(.saveFailed, "Suniye could not save the template: \(error.localizedDescription)")
        }
        guard let template else {
            throw ControlError(.notFound, "No template with the ID \(params.id).")
        }
        return TemplateDetail(id: template.id, name: template.name, sections: template.sections)
    }

    private static func checkHasSections(_ id: String) throws {
        guard id != MeetingTemplate.automaticID else {
            throw ControlError(.invalidValue, "Automatic has no sections. It picks Interview, Stand-up, 1:1 or General for each meeting.")
        }
    }
}
