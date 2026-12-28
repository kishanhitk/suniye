import Foundation

/// The typing behavior of the keyboard: shift, layers, automatic capitals,
/// the two-space period, smart punctuation, autocorrection and the suggestion bar.
@MainActor
public final class TypingEngine {
    public enum Shift: Equatable, Sendable {
        case off, on, locked
    }

    public enum Layer: Equatable, Sendable {
        case letters, numbers, symbols
    }

    private static let doubleTapInterval: TimeInterval = 0.35

    public private(set) var shift: Shift = .off
    public private(set) var layer: Layer = .letters
    /// Up to three cells, in bar order.
    public private(set) var suggestions: [Suggestion] = []
    public private(set) var traits = FieldTraits()
    public private(set) var settings = TypingSettings()
    /// Called after shift, layer, suggestions or letter odds change.
    public var onChange: (@MainActor () -> Void)?

    /// How likely each letter is to come next. Even off the letters page, in caps lock, in fields
    /// that are not plain text or that do not take autocorrection, with a selection, and with the
    /// cursor inside a word.
    public var letterOdds: NextLetterOdds {
        guard layer == .letters, shift != .locked, traits.kind == .text, traits.autocorrects else { return .even }
        return wordOdds
    }

    private let target: TextTarget
    private let lexicon: Lexicon

    private var shiftByUser = false
    private var lastShiftTap = -TimeInterval.infinity
    /// The shift key is down. `typed`: another key acted meanwhile, so the press is not a tap.
    /// `tapTurnsOff`: the press did not turn shift on or lock it, so a tap turns it off.
    private var shiftPress: (tapTurnsOff: Bool, typed: Bool)?
    private var lastKeyWasSpace = false
    /// The engine put a space after a picked suggestion.
    private var addedSpace = false
    private var correction: (original: String, corrected: String)?
    /// The text before the cursor right after `insert(_:)`. The user did not type the word that
    /// ends it, so autocorrection leaves that word. A delete clears it, because the user can type
    /// the same text again.
    private var insertedBefore: String?
    /// The text before the cursor after the engine's last edit. A different
    /// text in `contextDidChange` means the host app or the user changed it.
    private var expectedBefore: String?
    private var wordOdds = NextLetterOdds.even

    /// How many completions to read for the word at the cursor. The suggestions use the first
    /// three, the letter odds use all of them.
    private static let completionLimit = 20

    private static let wordEnders: Set<Character> = [".", ",", "!", "?", ";", ":", ")", "]", "}", "\"", "\u{2026}"]
    private static let spaceAfter: Set<Character> = [".", ",", "!", "?", ";", ":", "\u{2026}"]
    private static let attaches: Set<Character> = spaceAfter.union([")", "]", "}"])

    public init(target: TextTarget, lexicon: Lexicon) {
        self.target = target
        self.lexicon = lexicon
    }

    /// A new field, or the same field with new traits or settings.
    public func begin(_ traits: FieldTraits, settings: TypingSettings) {
        self.traits = traits
        self.settings = settings
        layer = traits.kind == .number ? .numbers : .letters
        shift = .off
        shiftByUser = false
        shiftPress = nil
        resetTransientState()
        refresh()
    }

    /// The host app changed the text or the user moved the cursor.
    public func contextDidChange() {
        if target.textBeforeCursor != expectedBefore {
            resetTransientState()
            shiftByUser = false
        }
        refresh()
    }

    /// A character key. Letters come in lowercase; the engine applies shift.
    public func type(_ key: String) {
        insertCharacter(key, from: key, allowsSmartPunctuation: true)
    }

    /// A character picked on the accent panel of `key`. It goes in as the panel shows it,
    /// so a straight quote stays straight.
    public func typeAccent(_ character: String, from key: String) {
        insertCharacter(character, from: key, allowsSmartPunctuation: false)
    }

    private func insertCharacter(_ character: String, from key: String, allowsSmartPunctuation: Bool) {
        guard let first = character.first else { return }
        correction = nil
        var text = character
        if first.isLetter {
            if shift != .off { text = character.uppercased() }
        } else if Self.wordEnders.contains(first) {
            applyAutocorrection()
        }
        var spaceToAdd = false
        if addedSpace, !target.hasSelection, Self.attaches.contains(first) {
            target.deleteBackward()
            spaceToAdd = Self.spaceAfter.contains(first)
        }
        if allowsSmartPunctuation, smartQuotes, first == "\"" || first == "'" {
            text = TextRules.smartQuote(first, after: target.textBeforeCursor)
        } else if allowsSmartPunctuation, smartDashes, first == "-", !target.hasSelection, target.textBeforeCursor.last == "-" {
            target.deleteBackward()
            text = "\u{2014}"
        }
        target.insert(spaceToAdd ? text + " " : text)
        addedSpace = spaceToAdd
        lastKeyWasSpace = false
        if shiftPress == nil, shift == .on {
            shift = .off
            shiftByUser = false
        }
        // A contraction continues on the letters.
        if key == "'" {
            returnToLetters()
        }
        finishKey()
    }

    public func space() {
        if lastKeyWasSpace, settings.periodShortcut, traits.kind == .text, !target.hasSelection,
           TextRules.endsWithWordAndSpace(target.textBeforeCursor) {
            target.deleteBackward()
            target.insert(". ")
            lastKeyWasSpace = false
            correction = nil
        } else {
            applyAutocorrection()
            target.insert(" ")
            lastKeyWasSpace = true
        }
        addedSpace = false
        returnToLetters()
        finishKey()
    }

    public func returnKey() {
        applyAutocorrection()
        target.insert("\n")
        resetTransientState()
        finishKey()
    }

    public func deleteBackward() {
        target.deleteBackward()
        lastKeyWasSpace = false
        addedSpace = false
        insertedBefore = nil
        finishKey()
    }

    /// The faster delete of a held delete key: one word at a time.
    public func deleteWordBackward() {
        let count = target.hasSelection ? 1 : TextRules.wordDeleteLength(target.textBeforeCursor)
        for _ in 0..<count {
            target.deleteBackward()
        }
        lastKeyWasSpace = false
        addedSpace = false
        insertedBefore = nil
        finishKey()
    }

    /// The shift key went down, and shift stays on while the key is down. When the setting allows
    /// caps lock, two presses within the double-tap time lock capitals.
    public func pressShift() {
        let now = ProcessInfo.processInfo.systemUptime
        let doubleTap = settings.enablesCapsLock && now - lastShiftTap < Self.doubleTapInterval
        shiftPress = (tapTurnsOff: shift != .off && !doubleTap, typed: false)
        if doubleTap {
            shift = .locked
            lastShiftTap = -.infinity
        } else {
            if shift == .off { shift = .on }
            lastShiftTap = now
        }
        shiftByUser = true
        onChange?()
    }

    /// The shift key went up. A tap turns shift off if it was on or locked before the press.
    /// After other keys acted with shift down, automatic capitals set shift again; caps lock stays.
    public func releaseShift() {
        guard let press = shiftPress else { return }
        shiftPress = nil
        if press.typed {
            if shift == .on { shiftByUser = false }
            refresh()
        } else if press.tapTurnsOff {
            shift = .off
            shiftByUser = false
            onChange?()
        }
    }

    /// A key that the engine does not type acted, such as the dictation key. As after any key,
    /// a shift key that is down has been used, so its release is not a tap.
    public func otherKeyActed() {
        finishKey()
    }

    public func show(_ layer: Layer) {
        guard layer != self.layer else { return }
        self.layer = layer
        onChange?()
    }

    public func pick(_ suggestion: Suggestion) {
        // The cells are from before the selection, and a replace would delete the selection.
        guard !target.hasSelection else {
            refresh()
            return
        }
        let word = String(TextRules.currentWord(in: target.textBeforeCursor))
        switch suggestion.kind {
        case .revert:
            guard let correction else { return }
            replaceWord(word, with: correction.original)
            lexicon.learn(correction.original)
            self.correction = nil
            lastKeyWasSpace = false
            addedSpace = false
            finishKey()
            return
        case .literal:
            lexicon.learn(suggestion.text)
        case .word:
            replaceWord(word, with: suggestion.text)
        }
        correction = nil
        if target.textAfterCursor.first == " " {
            target.moveCursor(by: 1)
        } else {
            target.insert(" ")
        }
        addedSpace = true
        lastKeyWasSpace = true
        finishKey()
    }

    /// Text that the user picked in a panel. Autocorrection leaves its last word.
    public func insert(_ text: String) {
        correction = nil
        target.insert(text)
        insertedBefore = target.textBeforeCursor
        lastKeyWasSpace = false
        addedSpace = false
        finishKey()
    }

    public func moveCursor(by characters: Int) {
        guard characters != 0 else { return }
        target.moveCursor(by: characters)
        resetTransientState()
        finishKey()
    }

    // MARK: - Private

    private func resetTransientState() {
        lastKeyWasSpace = false
        addedSpace = false
        correction = nil
        insertedBefore = nil
    }

    private func refresh() {
        let before = target.textBeforeCursor
        updateShift(before)
        if traits.kind == .text, traits.suggests, !target.hasSelection, !cursorInsideWord {
            let word = String(TextRules.currentWord(in: before))
            let completions = word.isEmpty ? [] : lexicon.completions(for: word, limit: Self.completionLimit)
            suggestions = makeSuggestions(before, word: word, completions: completions)
            wordOdds = word.isEmpty ? .wordStart : NextLetterOdds(prefix: word, completions: completions)
        } else {
            suggestions = []
            wordOdds = .even
        }
        expectedBefore = before
        onChange?()
    }

    /// Every key but shift ends here: shift, another key and shift is not a double tap,
    /// and a shift key that is down has been used.
    private func finishKey() {
        lastShiftTap = -.infinity
        shiftPress?.typed = true
        refresh()
    }

    /// Space and the apostrophe go back to the letters. Number fields keep their page.
    private func returnToLetters() {
        if traits.kind != .number {
            layer = .letters
        }
    }

    /// Automatic capitals from the text before the cursor. Caps lock and a shift key
    /// that is down keep their state.
    private func updateShift(_ before: String) {
        guard shift != .locked, shiftPress == nil else { return }
        let capital = switch settings.autoCapitalization ? traits.capitalization : .none {
        case .none: false
        case .words: TextRules.startsWord(before)
        case .sentences: TextRules.startsSentence(before)
        case .allCharacters: true
        }
        if capital {
            shift = .on
        } else if !shiftByUser {
            shift = .off
        }
    }

    private func applyAutocorrection() {
        guard settings.autoCorrection, let word = correctableWord(target.textBeforeCursor), let fix = correctionText(for: word), fix != word else { return }
        replaceWord(word, with: fix)
        correction = (word, fix)
    }

    /// The word before the cursor, unless autocorrection must leave it: text is selected, the
    /// cursor is inside the word, the word ends a hashtag, a handle, a path, an email address
    /// or a domain name, or it ends inserted text.
    private func correctableWord(_ before: String) -> String? {
        guard traits.autocorrects, traits.kind == .text, !target.hasSelection, !cursorInsideWord, before != insertedBefore else { return nil }
        let word = TextRules.currentWord(in: before)
        guard !word.isEmpty else { return nil }
        let tokenStart = before.dropLast(word.count).reversed().prefix { !$0.isWhitespace }
        if tokenStart.contains(where: { "#@/.".contains($0) }) { return nil }
        return String(word)
    }

    /// The text after the cursor continues the word before it.
    private var cursorInsideWord: Bool {
        target.textAfterCursor.first.map(TextRules.isWordCharacter) ?? false
    }

    private func correctionText(for word: String) -> String? {
        guard let fix = lexicon.autocorrection(for: word) else { return nil }
        return smartQuotes ? fix : fix.replacingOccurrences(of: "\u{2019}", with: "'")
    }

    private var smartQuotes: Bool { traits.smartQuotes && settings.smartPunctuation }
    private var smartDashes: Bool { traits.smartDashes && settings.smartPunctuation }

    /// Replaces the word before the cursor, deleting only the part that differs.
    private func replaceWord(_ word: String, with text: String) {
        let common = zip(word, text).prefix { $0 == $1 }.count
        for _ in 0..<(word.count - common) {
            target.deleteBackward()
        }
        target.insert(String(text.dropFirst(common)))
    }

    private func makeSuggestions(_ before: String, word: String, completions: [String]) -> [Suggestion] {
        guard !word.isEmpty else { return [] }
        let words = settings.predictiveText ? completions.prefix(3).map { Self.matchCase($0, to: word) } : []
        if let correction, word == correction.corrected {
            return [Suggestion(kind: .revert, text: correction.original)] + words.prefix(2).map { Suggestion(kind: .word, text: $0) }
        }
        if settings.predictiveText || settings.autoCorrection, let fix = correctableWord(before).flatMap(correctionText), fix != word {
            return [Suggestion(kind: .literal, text: word), Suggestion(kind: .word, text: fix, isDefault: settings.autoCorrection)]
                + words.filter { $0 != fix }.prefix(1).map { Suggestion(kind: .word, text: $0) }
        }
        guard settings.predictiveText else { return [] }
        return [Suggestion(kind: .literal, text: word)] + words.prefix(2).map { Suggestion(kind: .word, text: $0) }
    }

    /// A word typed with a capital first letter, or in capitals, keeps that case.
    static func matchCase(_ text: String, to typed: String) -> String {
        guard let first = typed.first, first.isUppercase else { return text }
        if typed.count > 1, typed.allSatisfy({ !$0.isLetter || $0.isUppercase }) {
            return text.uppercased()
        }
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}
