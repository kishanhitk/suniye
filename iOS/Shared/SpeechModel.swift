import Speech

/// The English model of Apple Speech that dictation uses: Apple's newer speech model where the
/// phone supports it, and the dictation model elsewhere.
enum SpeechModel {
    case speech(SpeechTranscriber)
    case dictation(DictationTranscriber)

    static func make() async -> SpeechModel? {
        let wanted = Locale.current.language.languageCode == .english ? Locale.current : Locale(identifier: "en-US")
        if SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) {
            return .speech(SpeechTranscriber(locale: locale, preset: .transcription))
        }
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: wanted) {
            return .dictation(DictationTranscriber(locale: locale, preset: .longDictation))
        }
        return nil
    }

    var module: any LocaleDependentSpeechModule {
        switch self {
        case .speech(let transcriber): transcriber
        case .dictation(let transcriber): transcriber
        }
    }

    var isInstalled: Bool {
        get async { await AssetInventory.status(forModules: [module]) == .installed }
    }

    /// Downloads the model if the phone does not have it, and asks iOS to keep it.
    func install() async throws {
        if let locale = module.selectedLocales.first {
            try await AssetInventory.reserve(locale: locale)
        }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
    }
}
