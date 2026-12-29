import Foundation

/// The short SKILL.md that tells a coding agent to run `suniye skill show`.
/// It never changes between versions; the guide comes from the installed tool.
public struct SkillStub: Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// The file is what install would write now.
        case current
        /// This app wrote it, and it differs from what install would write now.
        case outdated
        case missing
        /// Someone else's skill of the same name.
        case foreign
    }

    public struct Location: Codable, Equatable, Sendable {
        public var path: String
        public var state: State
    }

    static let stubVersion = "1"

    public let variant: ControlVariant
    public let bundleIdentifier: String
    /// The full path of the command line tool inside the app.
    public let toolPath: String

    public init(variant: ControlVariant, bundleIdentifier: String, toolPath: String) {
        self.variant = variant
        self.bundleIdentifier = bundleIdentifier
        self.toolPath = toolPath
    }

    /// `$HOME`, as a shell sets it, else the account's home folder.
    public static func homeDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let home = environment["HOME"], !home.isEmpty {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    /// Claude Code reads `~/.claude/skills`; Codex, Cursor, Gemini CLI, Copilot
    /// and OpenCode read `~/.agents/skills`.
    public func files(home: URL) -> [URL] {
        [".claude/skills", ".agents/skills"].map { folder in
            home.appendingPathComponent(folder, isDirectory: true)
                .appendingPathComponent(variant.commandName, isDirectory: true)
                .appendingPathComponent("SKILL.md", isDirectory: false)
        }
    }

    public var text: String {
        let product = variant == .preview ? "Suniye Preview" : "Suniye"
        return """
        ---
        name: \(variant.commandName)
        description: Read and change the \(product) dictation app on this Mac with the \(variant.commandName) command. Use it for the user's meeting notes, meeting summaries, meeting transcripts, dictation history, Magic Format prompts, vocabulary, meeting templates and \(product) settings.
        metadata:
          suniye-stub: "\(Self.stubVersion)"
          suniye-bundle-id: \(bundleIdentifier)
        ---
        <!-- Installed by \(product). Remove it with "\(variant.commandName) skill remove". -->

        Run `\(Self.shellQuoted(toolPath)) skill show` and follow the guide it prints. The guide comes from the installed \(product), so it matches that version. When `\(variant.commandName)` is on PATH, it is the same command.

        """
    }

    /// The path as one literal shell word: no `$`, backtick or space in it
    /// changes the command.
    public static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public func state(of file: URL) -> State {
        guard let existing = try? String(contentsOf: file, encoding: .utf8) else {
            return FileManager.default.fileExists(atPath: file.path) ? .foreign : .missing
        }
        if existing == text {
            return .current
        }
        return isOurs(existing) ? .outdated : .foreign
    }

    public func locations(home: URL) -> [Location] {
        files(home: home).map { Location(path: $0.path, state: state(of: $0)) }
    }

    /// Writes missing and outdated stubs. A foreign skill stays unless `force`.
    @discardableResult
    public func install(home: URL, force: Bool) throws -> [Location] {
        for file in files(home: home) {
            switch state(of: file) {
            case .current:
                continue
            case .foreign where !force:
                continue
            case .missing, .outdated, .foreign:
                try write(file)
            }
        }
        return locations(home: home)
    }

    /// Deletes this app's stubs, and their folders when they are then empty.
    @discardableResult
    public func remove(home: URL) throws -> [Location] {
        let fileManager = FileManager.default
        for file in files(home: home) where [.current, .outdated].contains(state(of: file)) {
            try fileManager.removeItem(at: file)
            let folder = file.deletingLastPathComponent()
            if (try? fileManager.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try fileManager.removeItem(at: folder)
            }
        }
        return locations(home: home)
    }

    /// Rewrites this app's outdated stubs, for example after the app moved.
    /// It creates no stub and leaves a foreign skill alone.
    @discardableResult
    public func refresh(home: URL) throws -> [URL] {
        var rewritten: [URL] = []
        for file in files(home: home) where state(of: file) == .outdated {
            try write(file)
            rewritten.append(file)
        }
        return rewritten
    }

    /// The front matter says `suniye-stub` and this app's bundle ID.
    private func isOurs(_ text: String) -> Bool {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else {
            return false
        }
        let frontMatter = lines[1..<end]
        return frontMatter.contains { $0.hasPrefix("suniye-stub:") }
            && frontMatter.contains("suniye-bundle-id: \(bundleIdentifier)")
    }

    private func write(_ file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file, options: .atomic)
    }
}
