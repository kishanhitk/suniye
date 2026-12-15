/// Word knowledge the typing engine asks for. The keyboard gives the system's
/// spell checker plus the user's own words.
@MainActor
public protocol Lexicon: AnyObject {
    /// The correction to apply when the word ends, or nil to keep it.
    func autocorrection(for word: String) -> String?
    /// Words that start with `prefix`, most likely first, without `prefix` itself.
    func completions(for prefix: String, limit: Int) -> [String]
    /// The lexicon learned the word from the user.
    func hasLearned(_ word: String) -> Bool
    /// The user kept this spelling: learn it now, and never correct it. `caseKnown` is false when
    /// automatic capitals or capitals for emphasis can have set the case.
    func keep(_ word: String, caseKnown: Bool)
    /// The user typed the word and left it. A word that the spell checker does not know, and that
    /// no correction applies to, is learned after a few uses.
    func use(_ word: String, caseKnown: Bool)
    /// The user removed the word from the suggestions: forget it, and never suggest it again.
    func remove(_ word: String)
}
