import Accelerate
import Foundation

extension CohereTranscribe {
    /// The graph of `terms` in `vocabulary`; nil when no term has a token.
    static func termGraph(_ terms: [String], vocabulary: CohereVocabulary) -> CohereTermGraph? {
        let graph = CohereTermGraph(terms: terms, vocabulary: vocabulary)
        return graph.isEmpty ? nil : graph
    }
}

/// The user's vocabulary as a prefix tree of term token sequences, with
/// Aho-Corasick failure links, for `CohereBiasedGreedySearch`.
///
/// Each term matches in these spellings, each as the tokenizer splits it:
/// - as typed, anywhere;
/// - with an upper-case first letter, when the term is all lower case, only
///   where the match starts a sentence;
/// - as typed after an opening quote or bracket, where the tokenizer splits it
///   without the word-start mark.
nonisolated struct CohereTermGraph: Sendable {
    /// What holds where a match starts. A node of the sentence-start or opener
    /// spellings only takes a match that started where its condition held.
    struct StartConditions: OptionSet, Sendable {
        let rawValue: UInt8

        static let sentenceStart = StartConditions(rawValue: 1)
        static let afterOpener = StartConditions(rawValue: 2)
    }

    /// The open match: its node, and the conditions where it started.
    struct State: Equatable, Sendable {
        fileprivate let node: Int
        fileprivate let start: StartConditions
    }

    private struct Node: Sendable {
        var children: [Int64: Int] = [:]
        var fail = -1
        let depth: Int
        /// The conditions of the spellings through the node, one of which must
        /// hold where a match started; nil when a spelling as typed passes too.
        var requires: StartConditions?
        var isTermEnd = false
        /// As `requires`, for the spellings that end at the node.
        var endRequires: StartConditions?
    }

    private var nodes = [Node(depth: 0)]
    /// Per token ID: a match can complete before it.
    private let endsWord: [Bool]
    private let endsSentence: [Bool]
    private let endsWithOpener: [Bool]

    private static let rootNode = 0
    private static let sentenceEnds: Set<Character> = [".", "!", "?"]
    private static let openers: Set<Character> = ["\"", "'", "(", "[", "\u{201C}", "\u{2018}"]
    /// The apostrophe inside a word is its own piece, so `'` opens a quote
    /// only in a piece where it follows the word-start mark.
    private static let apostrophe: Character = "'"

    let root = State(node: CohereTermGraph.rootNode, start: [])

    var isEmpty: Bool {
        nodes[Self.rootNode].children.isEmpty
    }

    init(terms: [String], vocabulary: CohereVocabulary) {
        let wordBoundary = String(CohereVocabulary.wordBoundary)
        endsWord = vocabulary.pieces.indices.map { id in
            let piece = vocabulary.pieces[id]
            return Int64(id) == vocabulary.endOfTextID || piece.hasPrefix(wordBoundary)
                || !piece.contains { $0.isLetter || $0.isNumber }
        }
        endsSentence = vocabulary.pieces.map { $0.last.map(Self.sentenceEnds.contains) ?? false }
        endsWithOpener = vocabulary.pieces.map { piece in
            guard let last = piece.last, Self.openers.contains(last) else {
                return false
            }
            return last != Self.apostrophe || piece.dropLast().last == CohereVocabulary.wordBoundary
        }

        let quote = vocabulary.tokenIDs(for: "\"")
        for term in terms {
            for (tokens, requires) in Self.spellings(of: term, vocabulary: vocabulary, quote: quote) {
                insert(tokens, requires: requires)
            }
        }
        linkFailures()
    }

    /// The token sequences of `term`, each with the condition it needs where it
    /// starts, or nil for the spelling as typed.
    private static func spellings(
        of term: String,
        vocabulary: CohereVocabulary,
        quote: [Int64]
    ) -> [(tokens: [Int64], requires: StartConditions?)] {
        let typed = term.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var spellings: [(tokens: [Int64], requires: StartConditions?)] = [(vocabulary.tokenIDs(for: typed), nil)]
        if typed == typed.lowercased(), typed != typed.uppercased() {
            spellings.append((vocabulary.tokenIDs(for: typed.prefix(1).uppercased() + typed.dropFirst()), .sentenceStart))
        }
        let quoted = vocabulary.tokenIDs(for: "\"" + typed)
        if quoted.starts(with: quote), quoted.count > quote.count {
            spellings.append((Array(quoted.dropFirst(quote.count)), .afterOpener))
        }
        var unique: [(tokens: [Int64], requires: StartConditions?)] = []
        for spelling in spellings where !spelling.tokens.isEmpty && !unique.contains(where: { $0.tokens == spelling.tokens }) {
            unique.append(spelling)
        }
        return unique
    }

    private mutating func insert(_ tokens: [Int64], requires: StartConditions?) {
        var node = Self.rootNode
        for token in tokens {
            if let child = nodes[node].children[token] {
                nodes[child].requires = Self.either(nodes[child].requires, requires)
                node = child
            } else {
                nodes.append(Node(depth: nodes[node].depth + 1, requires: requires))
                nodes[node].children[token] = nodes.count - 1
                node = nodes.count - 1
            }
        }
        nodes[node].endRequires = nodes[node].isTermEnd ? Self.either(nodes[node].endRequires, requires) : requires
        nodes[node].isTermEnd = true
    }

    /// The conditions of two spellings together: nil when either needs none.
    private static func either(_ first: StartConditions?, _ second: StartConditions?) -> StartConditions? {
        guard let first, let second else {
            return nil
        }
        return first.union(second)
    }

    /// Whether a match that started under `start` meets `requires`.
    private static func holds(_ requires: StartConditions?, at start: StartConditions) -> Bool {
        requires.map { !$0.isDisjoint(with: start) } ?? true
    }

    /// Breadth first: a node's failure link is the longest proper suffix of its
    /// path that is a path from the root through nodes that need no start
    /// condition, since a suffix does not start where the match started.
    private mutating func linkFailures() {
        var queue = Array(nodes[Self.rootNode].children.values)
        for child in queue {
            nodes[child].fail = Self.rootNode
        }
        var next = 0
        while next < queue.count {
            let node = queue[next]
            next += 1
            for (token, child) in nodes[node].children {
                var fail = nodes[node].fail
                var target = Self.rootNode
                while fail >= 0 {
                    if let suffix = nodes[fail].children[token], nodes[suffix].requires == nil {
                        target = suffix
                        break
                    }
                    fail = nodes[fail].fail
                }
                nodes[child].fail = target
                queue.append(child)
            }
        }
    }

    /// Whether the match of `state` is a whole term, spelled in a way that its
    /// start allows.
    func isTermEnd(_ state: State) -> Bool {
        nodes[state.node].isTermEnd && Self.holds(nodes[state.node].endRequires, at: state.start)
    }

    /// The tokens of the open match.
    func depth(of state: State) -> Int {
        nodes[state.node].depth
    }

    /// The conditions that hold at the token after `previous`, the last token of
    /// the text so far, which is nil when the text has no token yet.
    func startConditions(after previous: Int64?) -> StartConditions {
        guard let previous else {
            return .sentenceStart
        }
        var conditions: StartConditions = []
        if endsSentence[Int(previous)] {
            conditions.insert(.sentenceStart)
        }
        if endsWithOpener[Int(previous)] {
            conditions.insert(.afterOpener)
        }
        return conditions
    }

    /// The state after `token`, and whether the token completed a whole-term
    /// match: a match completes only when the token after it starts a word.
    /// After a completed match that `token` does not continue, a new match
    /// starts at `token`.
    func step(_ state: State, token: Int64, start: StartConditions) -> (state: State, completed: Bool) {
        let completed = isTermEnd(state) && endsWord[Int(token)]
        if state.node != Self.rootNode, let child = child(of: state.node, token: token, start: state.start) {
            return (State(node: child, start: state.start), completed)
        }
        return (fallBack(from: completed ? Self.rootNode : state.node, token: token, start: start), completed)
    }

    /// The state when the match at `node` cannot take `token`: the longest
    /// suffix of the match that a term starts with, followed by `token`, or a
    /// new match from the root. Only a new match has the conditions of `start`.
    private func fallBack(from node: Int, token: Int64, start: StartConditions) -> State {
        var current = node == Self.rootNode ? Self.rootNode : nodes[node].fail
        while current >= 0 {
            let conditions: StartConditions = current == Self.rootNode ? start : []
            if let child = child(of: current, token: token, start: conditions) {
                return State(node: child, start: conditions)
            }
            current = nodes[current].fail
        }
        return root
    }

    private func child(of node: Int, token: Int64, start: StartConditions) -> Int? {
        guard let child = nodes[node].children[token], Self.holds(nodes[child].requires, at: start) else {
            return nil
        }
        return child
    }
}

/// Greedy decoding with a score bonus for the user's terms (shallow fusion).
///
/// At each step, a token of the model's top `candidateCount` that continues or
/// starts a term match gets `bonus` added to its logit, and the best score
/// wins. When the model's own token is end of text, no token gets the bonus.
/// While a match that the bonus forced is open, only a token that continues
/// or completes it can get the bonus. A forced match must complete as a whole
/// term at a word end. When a match does not complete, the search goes back
/// to the token that the match started or was forced with, and that token gets
/// no bonus at that position again while the text before it stays the same,
/// so that another term can start there. The search goes back for a match
/// that the model chose itself only when another term would start at that
/// position.
nonisolated struct CohereBiasedGreedySearch {
    /// Only these most likely tokens of a step can get the bonus.
    static let candidateCount = 10
    /// The score that each token of a term adds to the token's logit.
    static let bonus: Float = 5

    struct Result {
        /// The text without end of text; when the search did not reach end of
        /// text, the text at the token limit.
        let tokens: [Int64]
        let reachedEnd: Bool
    }

    /// A token of an open match, and the search as it was before that token.
    /// A class: it holds the matches that were open before it.
    private final class MatchToken<Cache> {
        let index: Int
        let token: Int64
        /// The tokens of the match up to and with `token`.
        let depth: Int
        let step: (logits: [Float], cache: Cache)
        let state: CohereTermGraph.State
        let openedBefore: MatchToken?
        let forcedBefore: MatchToken?

        init(
            index: Int,
            token: Int64,
            depth: Int,
            step: (logits: [Float], cache: Cache),
            state: CohereTermGraph.State,
            openedBefore: MatchToken?,
            forcedBefore: MatchToken?
        ) {
            self.index = index
            self.token = token
            self.depth = depth
            self.step = step
            self.state = state
            self.openedBefore = openedBefore
            self.forcedBefore = forcedBefore
        }
    }

    let graph: CohereTermGraph
    let endOfTextID: Int64
    /// The most tokens that a text can have, end of text included.
    let tokenLimit: Int

    init(graph: CohereTermGraph, endOfTextID: Int64, tokenLimit: Int) {
        precondition(tokenLimit > 0, "a search needs a token limit")
        self.graph = graph
        self.endOfTextID = endOfTextID
        self.tokenLimit = tokenLimit
    }

    /// `prompt` and `decode` are as in `CohereBeamSearch.run`; `decode` may get
    /// a cache that an earlier step already extended, when a match is taken back.
    func run<Cache>(
        prompt: (logits: [Float], cache: Cache),
        decode: (_ token: Int64, _ cache: Cache) throws -> (logits: [Float], cache: Cache)
    ) rethrows -> Result {
        var tokens: [Int64] = []
        var step = prompt
        var state = graph.root
        /// The first token of the open match, when the model chose it and
        /// another term would start there.
        var opened: MatchToken<Cache>?
        /// The first token of the open match that the bonus chose.
        var forced: MatchToken<Cache>?
        /// The tokens that get no bonus at a position.
        var excluded: [Int: Set<Int64>] = [:]

        func goBack(to match: MatchToken<Cache>) {
            tokens.removeSubrange(match.index...)
            step = match.step
            state = match.state
            excluded = excluded.filter { $0.key <= match.index }
            excluded[match.index, default: []].insert(match.token)
            opened = match.openedBefore
            forced = match.forcedBefore
        }

        /// The open match that the model chose, when `following` does not
        /// continue it.
        func failedChoice(_ following: CohereTermGraph.State) -> MatchToken<Cache>? {
            guard forced == nil, let open = opened, graph.depth(of: following) != open.depth + tokens.count - open.index else {
                return nil
            }
            return open
        }

        while true {
            let index = tokens.count
            let modelToken = Int64(vDSP.indexOfMaximum(step.logits).0)
            let start = graph.startConditions(after: tokens.last)
            let forcedDepth = forced.map { $0.depth + index - $0.index }
            let token = modelToken == endOfTextID
                ? modelToken
                : choice(logits: step.logits, modelToken: modelToken, state: state, start: start, forcedDepth: forcedDepth, excluded: excluded[index] ?? [])

            if token == endOfTextID {
                if !graph.isTermEnd(state), let match = forced ?? failedChoice(graph.root) {
                    goBack(to: match)
                    continue
                }
                return Result(tokens: tokens, reachedEnd: true)
            }
            guard index + 1 < tokenLimit else {
                return Result(tokens: tokens, reachedEnd: false)
            }
            let (following, completed) = graph.step(state, token: token, start: start)
            let (openedBefore, forcedBefore) = (opened, forced)
            if completed {
                forced = nil
                opened = nil
            }
            if let match = forced, graph.depth(of: following) != match.depth + index - match.index {
                goBack(to: match)
                continue
            }
            if let match = failedChoice(following) {
                goBack(to: match)
                continue
            }
            let depth = graph.depth(of: following)
            func here() -> MatchToken<Cache> {
                MatchToken(index: index, token: token, depth: depth, step: step, state: state, openedBefore: openedBefore, forcedBefore: forcedBefore)
            }
            if opened.map({ depth != $0.depth + index - $0.index }) ?? true {
                let retryable = depth == 1 && token == modelToken && forced == nil
                    && choice(logits: step.logits, modelToken: token, state: state, start: start, forcedDepth: forcedDepth,
                              excluded: (excluded[index] ?? []).union([token])) != token
                opened = retryable ? here() : nil
            }
            if forced == nil, token != modelToken {
                forced = here()
            }
            tokens.append(token)
            step = try decode(token, step.cache)
            state = following
        }
    }

    /// The model's token, or the most likely of its top `candidateCount` that
    /// earns the bonus when the bonus lifts it above the model's token. While
    /// a forced match is open, only a token that continues it to
    /// `forcedDepth` or completes it earns the bonus.
    private func choice(
        logits: [Float],
        modelToken: Int64,
        state: CohereTermGraph.State,
        start: CohereTermGraph.StartConditions,
        forcedDepth: Int?,
        excluded: Set<Int64>
    ) -> Int64 {
        for candidate in Self.topTokens(of: logits) where !excluded.contains(candidate) {
            let (following, completed) = graph.step(state, token: candidate, start: start)
            guard following != graph.root else { continue }
            if let forcedDepth, !completed, graph.depth(of: following) != forcedDepth {
                continue
            }
            return candidate == modelToken || logits[Int(candidate)] + Self.bonus > logits[Int(modelToken)] ? candidate : modelToken
        }
        return modelToken
    }

    /// The `candidateCount` tokens with the highest logits, highest first.
    private static func topTokens(of logits: [Float]) -> [Int64] {
        var top: [(token: Int64, logit: Float)] = []
        top.reserveCapacity(candidateCount + 1)
        for (index, logit) in logits.enumerated() where top.count < candidateCount || logit > top[top.count - 1].logit {
            let position = top.firstIndex { logit > $0.logit } ?? top.count
            top.insert((Int64(index), logit), at: position)
            if top.count > candidateCount {
                top.removeLast()
            }
        }
        return top.map(\.token)
    }
}
