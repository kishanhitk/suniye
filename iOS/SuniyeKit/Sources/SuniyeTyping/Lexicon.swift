/// Word knowledge the typing engine asks for. The keyboard gives the system's
/// spell checker plus the user's own words.
@MainActor
public protocol Lexicon: AnyObject {
    /// The correction to apply when the word ends, or nil to keep it.
    func autocorrection(for word: String) -> String?
    /// Words that start with `prefix`, most likely first, without `prefix` itself.
    func completions(for prefix: String, limit: Int) -> [String]
    /// The user kept this spelling: never correct it again.
    func learn(_ word: String)
}
