import SuniyeTyping
import UIKit

/// The words of a busy dictation, in the host app's field as marked text: the app shows them
/// underlined at the cursor, and each new preview takes their place. The final text goes in over
/// them, and a cancel takes them out, so the text around the cursor never changes.
///
/// The host app makes marked text plain text when the user moves the cursor or the field. From
/// then on the words stay where they are, and the dictation puts nothing more in the field.
final class LiveText {
    private let target: ProxyTarget
    /// The space in front of the words, from the text before the cursor when the first words came.
    private var lead: String?
    /// The marked text, with its lead, and the field that shows it.
    private var shown: (text: String, document: UUID)?
    /// The host app made the words plain text.
    private(set) var isDetached = false

    init(target: ProxyTarget) {
        self.target = target
    }

    /// For each dictation, before its first words.
    func begin() {
        lead = nil
        shown = nil
        isDetached = false
    }

    func show(_ preview: DictationPreview) {
        let gap = preview.settled.isEmpty || preview.tentative.isEmpty ? "" : " "
        show(preview.settled + gap + preview.tentative)
    }

    /// Marked text takes the place of a selection, which a cancel could not bring back, so a
    /// dictation over a selection shows no words in the field.
    func show(_ words: String) {
        guard !isDetached else { return }
        if lead == nil {
            guard !words.isEmpty, !target.hasSelection else { return }
            lead = DictationText.insertion("", after: target.textBeforeCursor)
        }
        let text = words.isEmpty ? "" : (lead ?? "") + words
        target.setMarkedText(text)
        shown = (text, target.documentIdentifier)
    }

    /// False when the host app made the words plain text: the field or the text before the cursor
    /// changed under them. A host app can give only the end of the text before the cursor. The
    /// text before the cursor is current only when the host app reports a change.
    var isIntact: Bool {
        guard let shown else { return true }
        guard target.documentIdentifier == shown.document else { return false }
        let before = target.textBeforeCursor
        return shown.text.isEmpty || DictationText.canRemove(shown.text, before: before)
    }

    /// The words stay where they are, as plain text.
    func detach() {
        if shown != nil, !isOtherField {
            target.unmarkText()
        }
        lead = nil
        shown = nil
        isDetached = true
    }

    /// In another field the words are gone, and the text before the cursor there is not theirs.
    private var isOtherField: Bool {
        guard let shown else { return false }
        return target.documentIdentifier != shown.document
    }

    /// Puts `transcript` in over the words, or at the cursor when none show. Returns the text that
    /// went in, or nil after a detach.
    func commit(_ transcript: String) -> String? {
        if isOtherField { detach() }
        guard !isDetached else { return nil }
        guard let lead else {
            let text = DictationText.insertion(transcript, after: target.textBeforeCursor)
            target.insert(text)
            return text
        }
        let text = lead + transcript
        target.setMarkedText(text)
        target.unmarkText()
        self.lead = nil
        shown = nil
        return text
    }

    /// Takes the words out at the end of a dictation that puts no text in.
    func clear() {
        if lead != nil, !isOtherField {
            target.setMarkedText("")
            target.unmarkText()
        }
        begin()
    }
}
