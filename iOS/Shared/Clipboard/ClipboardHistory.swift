import Foundation

/// A text that the user copied, as the keyboard keeps it.
nonisolated struct Clip: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let text: String
    /// The last time that the keyboard read this text as a new copy. iOS does not tell when the
    /// user copied it.
    var copied: Date
    /// When the user pinned it. A pinned clip stays until the user deletes it.
    var pinned: Date?
    /// An unpinned clip stays for an hour from this time: its last copy, or when the user unpinned it.
    var keptSince: Date
}

/// What iOS does when the keyboard reads the clipboard: the user's "Paste from Other Apps"
/// setting, as the keyboard's reads show it. iOS gives no way to read the setting itself.
nonisolated enum PasteAccess: String, Codable, Sendable {
    /// No read has shown it yet. The keyboard reads only when the user opens the clipboard, so
    /// that iOS's paste prompt never shows without a tap.
    case unknown
    /// A read of a copy from another app gave text with no prompt. The keyboard reads each new copy.
    case allowed
    /// A read showed the prompt or gave no text. The keyboard reads only when the user opens the
    /// clipboard, and shows how to stop the prompt.
    case asks
}

/// The clips, and what the keyboard knows about the clipboard.
nonisolated struct ClipboardHistory: Codable, Equatable, Sendable {
    static let lifetime: TimeInterval = 60 * 60
    /// How long the bar offers the newest copy.
    static let offerTime: TimeInterval = 3 * 60
    static let maxRecent = 30
    static let maxPinned = 30
    /// A longer copy is not kept.
    static let maxLength = 20_000

    private(set) var clips: [Clip] = []
    /// The clipboard's change count when the keyboard last looked at it, so that it reads each
    /// copy once.
    var checkedChange: Int?
    var access = PasteAccess.unknown

    /// Newest copy first.
    var recent: [Clip] {
        clips.filter { $0.pinned == nil }.sorted { $0.copied > $1.copied }
    }

    /// Newest pin first.
    var pinned: [Clip] {
        clips.filter { $0.pinned != nil }.sorted { $0.pinned ?? .distantPast > $1.pinned ?? .distantPast }
    }

    var canPin: Bool {
        clips.count { $0.pinned != nil } < Self.maxPinned
    }

    /// The clip that the user copied last, while it is newer than `offerTime`.
    func newestCopy(now: Date) -> Clip? {
        clips.max { $0.copied < $1.copied }.flatMap { now.timeIntervalSince($0.copied) < Self.offerTime ? $0 : nil }
    }

    /// Keeps a copy. The same text again moves its clip to the top. Text with no visible
    /// character, or longer than `maxLength`, is not kept.
    mutating func add(_ text: String, at date: Date) {
        guard text.utf16.count <= Self.maxLength, text.contains(where: { !$0.isWhitespace }) else { return }
        if let index = clips.firstIndex(where: { $0.text == text }) {
            clips[index].copied = date
            clips[index].keptSince = date
            return
        }
        clips.append(Clip(id: UUID(), text: text, copied: date, keptSince: date))
        trimRecent()
    }

    mutating func pin(_ id: Clip.ID, at date: Date) {
        guard canPin, let index = clips.firstIndex(where: { $0.id == id }), clips[index].pinned == nil else { return }
        clips[index].pinned = date
    }

    mutating func unpin(_ id: Clip.ID, at date: Date) {
        guard let index = clips.firstIndex(where: { $0.id == id }), clips[index].pinned != nil else { return }
        clips[index].pinned = nil
        clips[index].keptSince = date
        trimRecent()
    }

    mutating func delete(_ id: Clip.ID) {
        clips.removeAll { $0.id == id }
    }

    /// For when the user turns history off. The access goes back to unknown, because the user can
    /// change the iOS setting while history is off. `checkedChange` stays: after the user allows
    /// one paste of a copy, iOS lets the keyboard read that copy again with no prompt, so a new
    /// read of it would set `allowed` by mistake.
    mutating func removeClips() {
        clips = []
        access = .unknown
    }

    mutating func removeExpired(now: Date) {
        clips.removeAll { $0.pinned == nil && now.timeIntervalSince($0.keptSince) >= Self.lifetime }
    }

    /// By keptSince, not by copy time, so that a clip that the user unpinned keeps its hour.
    private mutating func trimRecent() {
        let extra = clips.filter { $0.pinned == nil }.sorted { $0.keptSince > $1.keptSince }.dropFirst(Self.maxRecent).map(\.id)
        clips.removeAll { extra.contains($0.id) }
    }
}
