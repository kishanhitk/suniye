import Foundation
import os

/// The keyboard's clipboard history. iOS runs a keyboard only while it is on screen, so a copy is
/// saved only when it is still on the clipboard as the keyboard shows, or when the user makes it
/// while the keyboard shows.
final class KeyboardClipboard {
    private static let log = Logger(category: "clipboard")
    /// After the history or the offered copy changed.
    var onChange: (() -> Void)?
    private(set) var history = ClipboardHistory()
    /// The copy that the bar offers: the newest one, for `offerTime`. Typing hides it until the next
    /// copy or the next show of the keyboard.
    private(set) var offer: Clip?
    private let store: ClipboardStore
    /// True while a password, code or card field has focus. A copy that is new then is never read.
    private let fieldTakesSecrets: () -> Bool
    private var watch: Task<Void, Never>?
    private var isChecking = false
    /// The user opened the clipboard while a check ran, so the check runs again and reads.
    private var opensPending = false
    private var offersCopiesAfter = Date.distantPast

    init(store: ClipboardStore, fieldTakesSecrets: @escaping () -> Bool) {
        self.store = store
        self.fieldTakesSecrets = fieldTakesSecrets
    }

    /// Reloads the history, which the app can have deleted, and looks at the clipboard each second.
    func keyboardWillAppear() {
        offersCopiesAfter = .distantPast
        update()
        watch?.cancel()
        watch = Task { [weak self] in
            while !Task.isCancelled, let self {
                await check()
                updateOffer()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// A read that waits for the user to answer iOS's prompt ends on its own.
    func keyboardWillHide() {
        watch?.cancel()
        watch = nil
    }

    /// The user opened the clipboard, so a new copy is read now, even if iOS asks first. The
    /// reload drops the clips that expired while the keyboard showed.
    func opened() {
        update()
        opensPending = true
        Task { await check() }
    }

    func dismissOffer() {
        offersCopiesAfter = .now
        updateOffer()
    }

    func pin(_ clip: Clip) {
        update { $0.pin(clip.id, at: .now) }
    }

    func unpin(_ clip: Clip) {
        update { $0.unpin(clip.id, at: .now) }
    }

    func delete(_ clip: Clip) {
        update { $0.delete(clip.id) }
    }

    /// Reads a new copy if iOS reads it without the prompt, or if the user opened the clipboard.
    private func check() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        repeat {
            let opening = opensPending
            opensPending = false
            await checkOnce(opening: opening)
        } while opensPending
    }

    private func checkOnce(opening: Bool) async {
        let count = await ClipboardRead.changeCount()
        guard count != history.checkedChange else { return }
        let skips = fieldTakesSecrets()
        guard skips || opening || history.access == .allowed else { return }
        // Before the read, so that a read that ends the keyboard, as of a very large text, does
        // not run again at each show.
        setChecked(count)
        guard !skips else { return }
        let read = await ClipboardRead.read()
        let now = Date.now
        setChecked(read.change) { history in
            // The user can turn history off while the read waits for the paste prompt.
            guard SharedSetting.clipboardHistory.isOn else { return }
            if case .text(let text) = read.content {
                history.add(text, at: now)
            }
            if let access = read.access {
                history.access = access
            }
        }
    }

    /// Saves `count` as looked at, with the changes in `body`. The count also goes into the
    /// history here, so that a copy is not read again while the file is out of reach.
    private func setChecked(_ count: Int, _ body: (inout ClipboardHistory) -> Void = { _ in }) {
        history.checkedChange = count
        update { history in
            history.checkedChange = count
            body(&history)
        }
    }

    /// Changes the history on disk, then here. With no change, it reloads the history and drops the
    /// clips that expired. While the file is out of reach, the history here stays as it is.
    private func update(_ body: (inout ClipboardHistory) -> Void = { _ in }) {
        do {
            history = try store.update(body)
        } catch {
            Self.log.error("Could not change the clipboard history: \(error, privacy: .public)")
        }
        offer = currentOffer()
        onChange?()
    }

    /// The offer ends `offerTime` after the copy, also while the keyboard shows.
    private func updateOffer() {
        let offer = currentOffer()
        guard offer != self.offer else { return }
        self.offer = offer
        onChange?()
    }

    private func currentOffer() -> Clip? {
        history.newestCopy(now: .now).flatMap { $0.copied > offersCopiesAfter ? $0 : nil }
    }
}
