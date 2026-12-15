import SuniyeTyping
import UIKit

/// The host app's text field, through the keyboard's document proxy.
final class ProxyTarget: TextTarget {
    private let proxy: UITextDocumentProxy

    init(proxy: UITextDocumentProxy) {
        self.proxy = proxy
    }

    var documentIdentifier: UUID { proxy.documentIdentifier }
    var textBeforeCursor: String { proxy.documentContextBeforeInput ?? "" }
    var textAfterCursor: String { proxy.documentContextAfterInput ?? "" }
    var hasSelection: Bool { !(proxy.selectedText ?? "").isEmpty }

    func insert(_ text: String) {
        proxy.insertText(text)
    }

    func deleteBackward() {
        proxy.deleteBackward()
    }

    func moveCursor(by characters: Int) {
        proxy.adjustTextPosition(byCharacterOffset: characters)
    }
}

extension FieldTraits {
    init(_ proxy: UITextDocumentProxy) {
        let capitalization: Capitalization = switch proxy.autocapitalizationType {
        case .none?: .none
        case .words?: .words
        case .allCharacters?: .allCharacters
        default: .sentences
        }
        let kind: Kind = switch proxy.keyboardType {
        case .URL?: .url
        case .emailAddress?: .email
        case .numberPad?, .asciiCapableNumberPad?: .numberPad
        case .decimalPad?: .decimalPad
        case .numbersAndPunctuation?, .phonePad?: .number
        default: .text
        }
        let returnKey: ReturnKey = switch proxy.returnKeyType {
        case .go?: .go
        case .google?, .search?, .yahoo?: .search
        case .join?: .join
        case .next?: .next
        case .route?: .route
        case .send?: .send
        case .done?: .done
        case .emergencyCall?: .emergencyCall
        case .continue?: .continue
        default: .default
        }
        self.init(
            capitalization: capitalization,
            autocorrects: proxy.autocorrectionType != .no && proxy.spellCheckingType != .no,
            // Apple's keyboard shows no words only when the field turns off both.
            suggests: proxy.autocorrectionType != .no || proxy.spellCheckingType != .no,
            smartQuotes: proxy.smartQuotesType == .yes || (proxy.smartQuotesType != .no && kind == .text),
            smartDashes: proxy.smartDashesType == .yes || (proxy.smartDashesType != .no && kind == .text),
            kind: kind,
            returnKey: returnKey,
            returnNeedsText: proxy.enablesReturnKeyAutomatically ?? false,
            takesSecrets: proxy.takesSecrets
        )
    }
}

extension UITextDocumentProxy {
    /// Password, code and card fields.
    var takesSecrets: Bool {
        if isSecureTextEntry == true { return true }
        guard let type = textContentType ?? nil else { return false }
        let secrets: [UITextContentType] = [.password, .newPassword, .oneTimeCode, .creditCardNumber, .creditCardSecurityCode]
        return secrets.contains(type)
    }
}
