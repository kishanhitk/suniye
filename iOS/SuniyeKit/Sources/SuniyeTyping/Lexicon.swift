/// Word knowledge the typing engine asks for. The keyboard gives the system's
/// spell checker plus the user's own words.
@MainActor
public protocol Lexicon: AnyObject {
    /// Off, the lexicon does not use the words and the word pairs that it learned from the user.
    /// The suggestions that the user removed stay removed. The engine sets it from the user's
    /// settings in `begin`.
    var personalizes: Bool { get set }
    /// The correction to apply when the word ends, or nil to keep it.
    func autocorrection(for word: String) -> String?
    /// Words that start with `prefix`, most likely first, without `prefix` itself. `previous` is
    /// the word before it in the sentence.
    func completions(for prefix: String, after previous: String?, limit: Int) -> [String]
    /// The words that the user types after `previous`, most likely first.
    func nextWords(after previous: String, limit: Int) -> [String]
    /// The lexicon learned the word from the user.
    func hasLearned(_ word: String) -> Bool
    /// The user kept this spelling: learn it now, and never correct it. `previous` is the word
    /// before it in the sentence. `caseKnown` is false when automatic capitals or capitals for
    /// emphasis can have set the case.
    func keep(_ word: String, after previous: String?, caseKnown: Bool)
    /// The word is in the text after the user typed or picked it. A word that the spell checker
    /// does not know, and that no correction applies to, is learned after a few uses. So is the
    /// pair of `previous` and the word.
    func use(_ word: String, after previous: String?, caseKnown: Bool)
    /// The user removed the word from the suggestions: forget it, and never suggest it again.
    func remove(_ word: String)
    /// The user removed the word from the suggestions after `previous`: forget the pair.
    func removeNextWord(_ word: String, after previous: String)
}
