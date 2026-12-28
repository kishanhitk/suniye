import Foundation
import SuniyeTyping

extension CurrencySigns {
    /// The signs Apple's English keyboard shows in the user's region.
    static let system = CurrencySigns(locale: .current)

    /// iOS keeps the signs in its keyboard files. Each sign comes from the first file that has it:
    /// the file for the locale's language and region, then the file for the language. A sign that
    /// neither file has is the US sign.
    init(locale: Locale) {
        let us = CurrencySigns.unitedStates
        guard let region = locale.region?.identifier, let language = locale.language.languageCode?.identifier else {
            self = us
            return
        }
        let files = ["\(language)_\(region)", language].compactMap { name in
            NSDictionary(contentsOfFile: "\(SystemFiles.root)/System/Library/TextInput/TextInput_\(language).bundle/Keyboard-\(name).plist")
        }
        func sign(_ key: String, else fallback: String) -> String {
            files.lazy.compactMap { $0[key] as? String }.first ?? fallback
        }
        self.init(
            main: sign("UI-PrimaryCurrencySign", else: us.main),
            others: us.others.indices.map { sign("UI-AlternateCurrencySign-\($0 + 1)", else: us.others[$0]) }
        )
    }
}
