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
    /// The original word of an autocorrection that the user undid or deleted into. The engine
    /// leaves this word as typed when it ends.
    private var rejectedWord: String?
    /// The user typed a letter since the last word end, so the next word end counts a use.
    private var typedWord = false
    /// The word that a delete put back in place of its autocorrection, with the text before it.
    /// The next key keeps the word, unless that key is a delete: the user then erases text and
    /// did not choose the word.
    private var undoneWord: (word: String, start: String)?
    /// The key that acts now, and the key before it, made the autocorrection.
    private var correctsNow = false
    private var correctedByLastKey = false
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
        lexicon.personalizes = settings.personalizedSuggestions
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
        keepUndoneWord()
        correction = nil
        var text = character
        if first.isLetter {
            if shift != .off { text = character.uppercased() }
            typedWord = true
        } else if Self.wordEnders.contains(first) {
            endWord()
        }
        var spaceToAdd = false
        if addedSpace, Self.attaches.contains(first) {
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
        keepUndoneWord()
        if lastKeyWasSpace, settings.periodShortcut, traits.kind == .text, TextRules.endsWithWordAndSpace(target.textBeforeCursor) {
            target.deleteBackward()
            target.insert(". ")
            lastKeyWasSpace = false
            correction = nil
        } else {
            endWord()
            target.insert(" ")
            lastKeyWasSpace = true
        }
        addedSpace = false
        returnToLetters()
        finishKey()
    }

    /// Keeps the autocorrection, so that a delete back into the word can undo or reject it.
    public func returnKey() {
        keepUndoneWord()
        endWord()
        target.insert("\n")
        lastKeyWasSpace = false
        addedSpace = false
        insertedBefore = nil
        finishKey()
    }

    public func deleteBackward() {
        if !undoCorrection() {
            undoneWord = nil
            noteRejection(deleting: 1)
            target.deleteBackward()
        }
        lastKeyWasSpace = false
        addedSpace = false
        insertedBefore = nil
        finishKey()
    }

    /// The faster delete of a held delete key: one word at a time.
    public func deleteWordBackward() {
        let count = target.hasSelection ? 1 : TextRules.wordDeleteLength(target.textBeforeCursor)
        undoneWord = nil
        noteRejection(deleting: count)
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
        keepUndoneWord()
        let before = target.textBeforeCursor
        let word = String(TextRules.currentWord(in: before))
        let start = String(before.dropLast(word.count))
        rejectedWord = nil
        typedWord = false
        switch suggestion.kind {
        case .revert:
            guard let correction else { return }
            replaceWord(word, with: correction.original)
            keep(correction.original, after: start)
            rejectedWord = correction.original
            self.correction = nil
            lastKeyWasSpace = false
            addedSpace = false
            finishKey()
            return
        case .literal:
            keep(suggestion.text, after: start)
        case .word:
            replaceWord(word, with: suggestion.text)
            use(suggestion.text, after: start)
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

    /// The user removed a suggestion from the bar.
    public func remove(_ suggestion: Suggestion) {
        guard suggestion.canRemove else { return }
        let before = target.textBeforeCursor
        if TextRules.currentWord(in: before).isEmpty, let previous = TextRules.previousWord(in: before) {
            lexicon.removeNextWord(suggestion.text, after: previous)
        } else {
            lexicon.remove(suggestion.text)
        }
        refresh()
    }

    /// Text that the user picked in a panel. Autocorrection leaves its last word.
    public func insert(_ text: String) {
        keepUndoneWord()
        correction = nil
        rejectedWord = nil
        typedWord = false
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
        rejectedWord = nil
        undoneWord = nil
        typedWord = false
        correctsNow = false
        correctedByLastKey = false
        insertedBefore = nil
    }

    private func refresh() {
        let before = target.textBeforeCursor
        updateShift(before)
        if traits.kind == .text, traits.suggests, !target.hasSelection, !cursorInsideWord {
            let word = String(TextRules.currentWord(in: before))
            let previous = TextRules.previousWord(in: String(before.dropLast(word.count)))
            let completions = word.isEmpty ? [] : lexicon.completions(for: word, after: previous, limit: Self.completionLimit)
            suggestions = word.isEmpty
                ? nextWords(after: previous)
                : makeSuggestions(before, word: word, completions: completions)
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
        correctedByLastKey = correctsNow
        correctsNow = false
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
        if autoCapitalizes(after: before) {
            shift = .on
        } else if !shiftByUser {
            shift = .off
        }
    }

    private func autoCapitalizes(after before: String) -> Bool {
        switch settings.autoCapitalization ? traits.capitalization : .none {
        case .none: false
        case .words: TextRules.startsWord(before)
        case .sentences: TextRules.startsSentence(before)
        case .allCharacters: true
        }
    }

    /// The word before the cursor ends: autocorrection replaces it, and the lexicon counts a use
    /// of the word that stays, when the user typed it. A word with a rejected correction stays,
    /// and the lexicon keeps it when the user typed it again. The undo cell already kept it.
    private func endWord() {
        let typed = typedWord
        typedWord = false
        defer { rejectedWord = nil }
        let before = target.textBeforeCursor
        guard let word = correctableWord(before) else { return }
        let start = String(before.dropLast(word.count))
        if isRejected(word) {
            if typed { keep(word, after: start) }
        } else if settings.autoCorrection, let fix = correctionText(for: word), fix != word {
            replaceWord(word, with: fix)
            correction = (word, fix)
            correctsNow = true
            if typed { use(fix, after: start) }
        } else if typed {
            use(word, after: start)
        }
    }

    private func isRejected(_ word: String) -> Bool {
        rejectedWord.map { $0.lowercased() == word.lowercased() } ?? false
    }

    /// The keyboard learns only when the user allows it, in text fields that take autocorrection,
    /// that do not capitalize each word or each letter, and that take no secrets.
    private var learns: Bool {
        settings.personalizedSuggestions && traits.kind == .text && traits.autocorrects && !traits.takesSecrets
            && (traits.capitalization == .sentences || traits.capitalization == .none)
    }

    /// `start` is the text before the word.
    private func keep(_ word: String, after start: String) {
        guard learns else { return }
        lexicon.keep(word, after: TextRules.previousWord(in: start), caseKnown: caseIsKnown(word, after: start))
    }

    /// `start` is the text before the word.
    private func use(_ word: String, after start: String) {
        guard learns else { return }
        lexicon.use(word, after: TextRules.previousWord(in: start), caseKnown: caseIsKnown(word, after: start))
    }

    /// False when capitals for emphasis or automatic capitals can have set the case: a word in
    /// capitals, or a word with a capital on only its first letter where the keyboard capitalizes
    /// by itself. `start` is the text before the word.
    private func caseIsKnown(_ word: String, after start: String) -> Bool {
        let letters = word.filter(\.isLetter)
        guard letters.contains(where: \.isUppercase) else { return true }
        if letters.count > 1, letters.allSatisfy(\.isUppercase) { return false }
        guard letters.first?.isUppercase == true, letters.dropFirst().allSatisfy(\.isLowercase) else { return true }
        return !autoCapitalizes(after: start)
    }

    /// A delete of `count` characters that goes into the word that autocorrection put in rejects
    /// the correction.
    private func noteRejection(deleting count: Int) {
        guard let correction, !target.hasSelection, let tail = textAfterCorrection(correction.corrected),
              count > tail.count
        else { return }
        rejectedWord = correction.original
        self.correction = nil
    }

    /// The delete key as the first key after the space or the punctuation that made an
    /// autocorrection: puts the typed word back in place of the correction and leaves the text
    /// after it. Not after the return key, because a new line that goes in again can send a
    /// message. False when there is no such autocorrection or the setting is off.
    private func undoCorrection() -> Bool {
        guard settings.deleteUndoesCorrection, correctedByLastKey, let correction, !target.hasSelection,
              let tail = textAfterCorrection(correction.corrected), !tail.isEmpty, !tail.contains(where: \.isNewline)
        else { return false }
        let before = target.textBeforeCursor
        for _ in 0..<tail.count {
            target.deleteBackward()
        }
        replaceWord(correction.corrected, with: correction.original)
        target.insert(tail)
        undoneWord = (correction.original, String(before.dropLast(correction.corrected.count + tail.count)))
        rejectedWord = correction.original
        self.correction = nil
        typedWord = false
        return true
    }

    private func keepUndoneWord() {
        guard let undoneWord else { return }
        self.undoneWord = nil
        keep(undoneWord.word, after: undoneWord.start)
    }

    /// The text after the corrected word, when that word is the last word before the cursor.
    private func textAfterCorrection(_ corrected: String) -> String? {
        let before = target.textBeforeCursor
        guard let range = before.range(of: corrected, options: .backwards),
              before[range.upperBound...].allSatisfy({ !TextRules.isWordCharacter($0) })
        else { return nil }
        return String(before[range.upperBound...])
    }

    /// The word before the cursor, unless autocorrection must leave it: the cursor is
    /// inside the word, the word ends a hashtag, a handle, a path, an email address
    /// or a domain name, or it ends inserted text.
    private func correctableWord(_ before: String) -> String? {
        guard traits.autocorrects, traits.kind == .text, !cursorInsideWord, before != insertedBefore else { return nil }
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

    /// The cells for the start of a word: the words that the user types after `previous`.
    private func nextWords(after previous: String?) -> [Suggestion] {
        guard settings.predictiveText, let previous else { return [] }
        return lexicon.nextWords(after: previous, limit: 3).map {
            Suggestion(kind: .word, text: $0, canRemove: settings.personalizedSuggestions)
        }
    }

    /// The cells for the word being typed. The user can remove words only while the keyboard
    /// learns from the user.
    private func makeSuggestions(_ before: String, word: String, completions: [String]) -> [Suggestion] {
        let canRemove = settings.personalizedSuggestions
        let words = settings.predictiveText ? completions.prefix(3).map { Self.matchCase($0, to: word) } : []
        func completion(_ text: String) -> Suggestion { Suggestion(kind: .word, text: text, canRemove: canRemove) }
        if let correction, word == correction.corrected {
            return [Suggestion(kind: .revert, text: correction.original)] + words.prefix(2).map(completion)
        }
        let literal = Suggestion(kind: .literal, text: word, canRemove: canRemove && lexicon.hasLearned(word))
        if settings.predictiveText || settings.autoCorrection, let fix = correctableWord(before).flatMap(correctionText), fix != word {
            let isDefault = settings.autoCorrection && !isRejected(word)
            return [literal, Suggestion(kind: .word, text: fix, isDefault: isDefault, canRemove: canRemove)]
                + words.filter { $0 != fix }.prefix(1).map(completion)
        }
        guard settings.predictiveText else { return [] }
        return [literal] + words.prefix(2).map(completion)
    }

    /// A word typed with a capital first letter, or in capitals, keeps that case. A word with a
    /// capital after its first letter ("iPhone", "macOS") keeps its own case unless the typed
    /// word is in capitals.
    static func matchCase(_ text: String, to typed: String) -> String {
        guard let first = typed.first, first.isUppercase else { return text }
        if typed.count > 1, typed.allSatisfy({ !$0.isLetter || $0.isUppercase }) {
            return text.uppercased()
        }
        guard !text.dropFirst().contains(where: \.isUppercase) else { return text }
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}
