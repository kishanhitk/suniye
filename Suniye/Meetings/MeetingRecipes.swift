import Foundation

/// Instructions that run on a meeting from the Ask field, by name.
struct MeetingRecipe: Codable, Equatable, Identifiable, Sendable {
    enum Scope: String, Codable, CaseIterable, Sendable {
        case meeting
        case allMeetings

        var title: String {
            switch self {
            case .meeting: "One meeting"
            case .allMeetings: "All meetings"
            }
        }
    }

    let id: String
    var name: String
    var instructions: String
    var scope: Scope

    var isBuiltIn: Bool {
        shipped != nil
    }

    /// The shipped version of a built-in recipe; nil for one the user added.
    var shipped: MeetingRecipe? {
        Self.builtIn.first { $0.id == id }
    }

    /// "Shorter summary" writes the summary again; every other recipe
    /// answers from the transcript and the notes.
    var rewritesSummary: Bool {
        id == Self.shorterSummary.id
    }

    /// The line under the name in the menu: a fixed line for a built-in
    /// recipe, else the first sentence of the instructions.
    var line: String {
        if let line = Self.lines[id] {
            return line
        }
        let text = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        var first = text
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, stop in
            first = sentence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? text
            stop = true
        }
        return first
    }

    var request: MeetingAskRecipe {
        MeetingAskRecipe(id: id, name: name, instructions: instructions)
    }

    static let followUpEmail = MeetingRecipe(id: "follow-up-email", name: "Follow-up email", instructions: """
    Write a short follow-up email from me to the people in the meeting.
    Start with a one-line greeting. Then thank them in one sentence, and list what we agreed and who does what next.
    End with a one-line closing.
    """, scope: .meeting)

    static let actionItems = MeetingRecipe(id: "action-items", name: "List action items", instructions: """
    List the action items of the meeting: one list item for each task.
    Say who does it, and by when if the meeting says.
    Leave out tasks that are already done.
    """, scope: .meeting)

    static let theirQuestions = MeetingRecipe(id: "their-questions", name: "What did they ask?", instructions: """
    List the questions that the other people in the meeting asked: one list item for each question.
    Add the short answer that the meeting gave, if it gave one.
    """, scope: .meeting)

    static let decisions = MeetingRecipe(id: "decisions", name: "Decisions", instructions: """
    List the decisions that the meeting made: one list item for each decision.
    Leave out ideas that the meeting did not agree on.
    """, scope: .meeting)

    static let shorterSummary = MeetingRecipe(id: "shorter-summary", name: "Shorter summary", instructions: """
    Write the summary again at half its length.
    Keep its sections and their headings.
    Keep every decision, task, date and number.
    """, scope: .meeting)

    static let builtIn = [followUpEmail, actionItems, theirQuestions, decisions, shorterSummary]

    /// The recipes above the Ask field of a meeting.
    static let chipIDs = [followUpEmail.id, actionItems.id, theirQuestions.id, decisions.id]

    private static let lines = [
        followUpEmail.id: "A short email to the people in the meeting",
        actionItems.id: "Who does what, and by when",
        theirQuestions.id: "Questions from the other people",
        decisions.id: "What the meeting agreed",
        shorterSummary.id: "Writes the summary again at half the length",
    ]
}

/// The user's recipes: the built-in ones with the user's edits, then the
/// ones the user added. Only edits and additions are on disk, so a changed
/// shipped recipe reaches every user who did not edit it.
actor MeetingRecipeStore {
    enum StoreError: LocalizedError {
        case unreadable

        var errorDescription: String? {
            "The saved recipes could not be read, so Suniye did not write over them."
        }
    }

    nonisolated let fileURL: URL

    init(fileURL: URL = MeetingRecipeStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    static func defaultFileURL() -> URL {
        MeetingStore.supportDirectory.appendingPathComponent(AppIdentity.current.isPreview ? "meeting-recipes-preview.json" : "meeting-recipes.json")
    }

    func recipes() -> [MeetingRecipe] {
        let saved = load() ?? []
        let builtIn = MeetingRecipe.builtIn.map { recipe in
            saved.first { $0.id == recipe.id } ?? recipe
        }
        return builtIn + saved.filter { !$0.isBuiltIn }
    }

    /// Saves the list of the recipe editor. A built-in recipe is stored only
    /// while it differs from the shipped one.
    func save(_ recipes: [MeetingRecipe]) throws {
        guard load() != nil else { throw StoreError.unreadable }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(recipes.filter { $0 != $0.shipped }).write(to: fileURL, options: .atomic)
    }

    /// The stored recipes; nil when the file is there but cannot be read.
    private func load() -> [MeetingRecipe]? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        do {
            return try JSONDecoder().decode([MeetingRecipe].self, from: Data(contentsOf: fileURL))
        } catch {
            AppLogger.shared.log(.error, "meeting recipes unreadable error=\(error.localizedDescription)")
            return nil
        }
    }
}

enum MeetingRecipeError: LocalizedError, Equatable {
    case emptyName(recipeID: String)

    var errorDescription: String? {
        "Every recipe needs a name."
    }
}
