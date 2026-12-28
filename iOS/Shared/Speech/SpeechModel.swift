import Speech

/// The English model of Apple Speech that dictation uses: Apple's newer speech model where the
/// phone supports it, and the dictation model elsewhere.
enum SpeechModel {
    /// `preview` hears the same audio and gives its words sooner, but less accurate ones, so the
    /// text comes from `text`.
    case speech(text: SpeechTranscriber, preview: SpeechTranscriber)
    /// Its live results come often enough for the preview, so it also gives the text.
    case dictation(DictationTranscriber)

    static func make() async -> SpeechModel? {
        let wanted = Locale.current.language.languageCode == .english ? Locale.current : Locale(identifier: "en-US")
        if SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) {
            return .speech(
                text: SpeechTranscriber(locale: locale, preset: .transcription),
                preview: SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            )
        }
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: wanted) {
            return .dictation(DictationTranscriber(locale: locale, preset: .progressiveLongDictation))
        }
        return nil
    }

    var modules: [any LocaleDependentSpeechModule] {
        switch self {
        case .speech(let text, let preview): [text, preview]
        case .dictation(let transcriber): [transcriber]
        }
    }

    var isInstalled: Bool {
        get async { await AssetInventory.status(forModules: modules) == .installed }
    }

    /// Downloads the model if the phone does not have it, and asks iOS to keep it.
    func install() async throws {
        if let locale = modules.first?.selectedLocales.first {
            try await AssetInventory.reserve(locale: locale)
        }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            try await request.downloadAndInstall()
        }
    }
}
