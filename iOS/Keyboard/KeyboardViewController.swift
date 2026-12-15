import SuniyeAnalytics
import SuniyeTyping
import SwiftUI
import UIKit

final class KeyboardViewController: UIInputViewController {
    private let keyboard = KeyboardView()
    private lazy var target = ProxyTarget(proxy: textDocumentProxy)
    private let lexicon = SystemLexicon()
    private lazy var engine = TypingEngine(target: target, lexicon: lexicon)
    private lazy var emojiPanel = makeEmojiPanel()
    private var emojiSearch: EmojiSearch?
    private lazy var searchView = makeSearchView()
    private let query = EmojiQuery()
    private lazy var searchEngine = TypingEngine(target: query, lexicon: NoWords())
    private let frequent = FrequentEmoji(store: .standard)
    private let heights = KeyboardHeights(store: .standard)
    private lazy var heightEditor = makeHeightEditor()
    /// The keys type into the emoji search. Held keys end before this changes, so that a key held
    /// through the change does not act on the other text.
    private var searching = false
    /// Between viewWillAppear and viewWillDisappear.
    private var isShown = false
    private var observers: [any NSObjectProtocol] = []
    private lazy var numberPad = makeNumberPad()
    private lazy var feedback = KeyFeedback(view: view)
    private lazy var dictation = DictationController(target: target, view: view, nano: nano, analytics: analytics)
    /// Without Full Access, the keyboard has no microphone, and Nano cannot write its marker and
    /// strikes to the App Group container.
    private var nano: NanoEngine? { hasFullAccess ? NanoEngine.shared : nil }
    /// The spool in the App Group container needs Full Access.
    private var analytics: SpoolingAnalytics? { hasFullAccess ? SpoolingAnalytics.shared : nil }
    private var heightConstraint: NSLayoutConstraint?
    /// A height setting that the keyboard asked iOS for, the keyboard's height when it asked, and
    /// when it stops waiting. iOS works through height changes one at a time, so a drag that asks
    /// for a height on each touch event leaves the keyboard far behind the finger. The next ask
    /// waits for this one. The keys keep the old setting until the new height arrives, so that they
    /// fill the keyboard while iOS resizes it.
    private var heightAsk: (setting: CGFloat, fromHeight: CGFloat, deadline: CFTimeInterval)?
    /// In case iOS does not resize the keyboard, the next ask goes after this many seconds.
    private static let heightWait: CFTimeInterval = 0.5
    /// Nil while clipboard history is off, and without Full Access.
    private var clipboard: KeyboardClipboard?
    private lazy var clipboardPanel = makeClipboardPanel()

    // iOS can make a new controller for each time the keyboard shows, in the same process.
    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    override func loadView() {
        let input = KeyboardInputView(frame: .zero, inputViewStyle: .keyboard)
        input.allowsSelfSizing = true
        view = input
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        keyboard.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboard)
        let height = view.heightAnchor.constraint(equalToConstant: keyboard.metrics.height)
        height.priority = .required - 1
        NSLayoutConstraint.activate([
            keyboard.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboard.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            keyboard.topAnchor.constraint(equalTo: view.topAnchor),
            keyboard.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height,
        ])
        heightConstraint = height

        keyboard.keys.onAction = { [weak self] action in self?.perform(action) }
        keyboard.keys.onKeyDown = { [weak self] in
            self?.feedback.keyDown()
            self?.keyboard.hasPressedKey = true
            self?.keyboard.bar.endRemoving()
        }
        keyboard.bar.onPick = { [weak self] suggestion in
            self?.clipboard?.dismissOffer()
            self?.engine.pick(suggestion)
        }
        keyboard.bar.onRemove = { [weak self] suggestion in self?.engine.remove(suggestion) }
        keyboard.bar.onClipboard = { [weak self] in self?.showClipboard() }
        keyboard.bar.onOffer = { [weak self] clip in
            self?.feedback.keyDown()
            self?.insert(clip)
        }
        engine.onChange = { [weak self] in self?.render() }
        searchEngine.onChange = { [weak self] in self?.render() }
        query.onChange = { [weak self] in self?.showSearchResults() }
        hasDictationKey = true
        setUpDictation()
        observeHostApp()
        Task {
            lexicon.load(await requestSupplementaryLexicon())
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // In case a hide turned back before viewDidDisappear.
        endSearch()
        keyboard.hasPressedKey = false
        keyboard.keys.showsCharacterPreview = SharedSetting.characterPreview.isOn
        keyboard.keys.showsTopRowNumbers = SharedSetting.topRowNumbers.isOn
        keyboard.metrics.numberRow = SharedSetting.numberRow.isOn
        keyboard.metrics.heightSetting = heights.setting
        updateClipboard()
        lexicon.reload(resets: LearnedWordsReset.count(in: AppGroup.defaults))
        engine.begin(FieldTraits(textDocumentProxy), settings: .stored)
        clipboard?.keyboardWillAppear()
        isShown = true
        syncRemoteIfShown()
        renderDictation(dictation.state)
        setHeightEditing(fieldContentType == .suniyeKeyboardHeight)
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        feedback.prepare()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        nano?.keyboardAppeared()
        if keyboard.showsHeightEditor {
            UIAccessibility.post(notification: .layoutChanged, argument: heightEditor.heightElement)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isShown = false
        lexicon.saveUses()
        keyboard.bar.endRemoving()
        dictation.reset()
        keyboard.cancelTouches()
        nano?.keyboardWillHide()
        clipboard?.keyboardWillHide()
    }

    /// The search and the clipboard end only after the keyboard slides away, because ending them
    /// changes the keys, and the search changes the height.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        endSearch()
        keyboard.hideClipboard()
        heightAsk = nil
        setHeightEditing(false)
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        lexicon.saveUses()
        dictation.memoryWarning()
        nano?.unload()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        updateMetrics()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let ask = heightAsk, view.bounds.height != ask.fromHeight else { return }
        heights.save(ask.setting)
        keyboard.metrics.heightSetting = ask.setting
        heightEditor.keyboardHeightChanged(to: view.bounds.height)
        askForNextHeight()
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        let traits = FieldTraits(textDocumentProxy)
        if traits != engine.traits {
            endSearch()
            engine.begin(traits, settings: engine.settings)
            syncRemoteIfShown()
        } else {
            engine.contextDidChange()
        }
        dictation.textDidChange()
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        super.selectionDidChange(textInput)
        dictation.textDidChange()
    }

    private func updateMetrics() {
        let width = view.bounds.width
        guard width > 0, let screen = view.window?.windowScene?.screen.bounds.size else { return }
        var metrics = KeyboardMetrics(
            width: width,
            screenLength: max(screen.width, screen.height),
            landscape: traitCollection.verticalSizeClass == .compact
        )
        metrics.numberRow = keyboard.metrics.numberRow
        metrics.heightSetting = keyboard.metrics.heightSetting
        guard metrics != keyboard.metrics else { return }
        keyboard.metrics = metrics
        // Turned, Suniye offers no emoji search yet.
        if metrics.landscape { endSearch() }
        render()
    }

    /// While a dictation is busy, its preview covers the keys, so no key acts. While the emoji
    /// search shows, the keys type into its field.
    private func perform(_ action: KeyAction) {
        if action.edits, !searching {
            dictation.typed()
            clipboard?.dismissOffer()
        }
        let typing = searching ? searchEngine : engine
        switch action {
        case .type(let key): typing.type(key)
        case .typeAccent(let character, let key): typing.typeAccent(character, from: key)
        case .shiftDown: typing.pressShift()
        case .shiftUp: typing.releaseShift()
        case .delete: typing.deleteBackward()
        case .deleteWord: typing.deleteWordBackward()
        case .show(let layer): typing.show(layer)
        case .space: typing.space()
        case .returnKey:
            if searching {
                // As Apple's, Done ends the search on the letters.
                endSearch()
                engine.show(.letters)
                UIAccessibility.post(notification: .layoutChanged, argument: keyboard.keys.returnKey)
            } else {
                engine.returnKey()
            }
        case .emoji:
            endSearch()
            keyboard.showEmoji(emojiPanel)
            render()
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
        case .moveCursor(let characters): typing.moveCursor(by: characters)
        case .nextKeyboard(let view, let event):
            if let event { handleInputModeList(from: view, with: event) }
        }
    }

    private func beginSearch() {
        if emojiSearch == nil {
            emojiSearch = EmojiSearch.load()
        }
        keyboard.cancelTouches()
        searching = true
        keyboard.showSearch(searchView)
        query.clear()
        searchEngine.begin(FieldTraits(capitalization: .none, autocorrects: false, suggests: false, smartQuotes: false, smartDashes: false), settings: engine.settings)
        showSearchResults()
        render()
        UIAccessibility.post(notification: .layoutChanged, argument: searchView.field.fieldElement)
    }

    private func endSearch() {
        guard searching else { return }
        keyboard.cancelTouches()
        searching = false
        keyboard.hideSearch()
        render()
    }

    /// With no words in the query, the frequently used emoji.
    private func showSearchResults() {
        let results = EmojiSearch.words(query.text).isEmpty ? frequent.list : emojiSearch?.results(for: query.text, frequent: frequent.list) ?? []
        searchView.show(query: query.text, results: results)
    }

    private func setUpDictation() {
        let bar = keyboard.dictationBar
        bar.onKeyDown = { [weak self] in
            guard let self else { return }
            keyboard.bar.endRemoving()
            engine.otherKeyActed()
            keyboard.keys.commitPresses()
            dictation.keyDown(hasFullAccess: hasFullAccess)
        }
        bar.onKeyUp = { [weak self] in self?.dictation.keyUp() }
        bar.onCancel = { [weak self] in self?.dictation.cancel() }
        bar.onUndo = { [weak self] in self?.dictation.undo() }
        bar.onChip = { [weak self] in self?.dictation.chip() }
        dictation.openApp = { [weak self] in
            guard let self else { return false }
            return await AppOpener.open(RemoteDictation.recordURL, from: view)
        }
        dictation.onChange = { [weak self] state in self?.renderDictation(state) }
        dictation.onEdit = { [weak self] in
            self?.clipboard?.dismissOffer()
            self?.engine.contextDidChange()
        }
        dictation.onPreview = { [weak self] preview in self?.keyboard.preview.show(preview) }
        keyboard.preview.onFinish = { [weak self] in self?.dictation.finish() ?? false }
        if hasFullAccess {
            dictation.prepare()
            DarwinSignal.listen()
            // The user comes back from the app, where the keyboard may have opened a dictation.
            let names = [DarwinSignal.recordingChanged.notification, DarwinSignal.waitingChanged.notification, .NSExtensionHostDidBecomeActive]
            observers += names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.syncRemoteIfShown() }
                }
            }
        }
        let wave = UIHostingController(rootView: DictationWave(model: bar.wave, voice: dictation.voice))
        wave.sizingOptions = []
        wave.safeAreaRegions = []
        addChild(wave)
        bar.setWaveView(wave.view)
        wave.didMove(toParent: self)
    }

    /// The keyboard can stay shown while the user works in another app, whose keyboard can save
    /// other learned words, or in Suniye, which can reset them.
    private func observeHostApp() {
        observers += [
            NotificationCenter.default.addObserver(forName: .NSExtensionHostWillResignActive, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lexicon.saveUses() }
            },
            NotificationCenter.default.addObserver(forName: .NSExtensionHostDidBecomeActive, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadWordsIfShown() }
            },
        ]
    }

    private func reloadWordsIfShown() {
        guard isShown else { return }
        lexicon.reload(resets: LearnedWordsReset.count(in: AppGroup.defaults))
        engine.contextDidChange()
    }

    /// The app's dictation shows only while the keyboard and its dictation controls do.
    private func syncRemoteIfShown() {
        guard isShown, hasFullAccess, !showsNumberPad else { return }
        dictation.syncRemote()
    }

    /// Apple's number pad covers the dictation controls.
    private var showsNumberPad: Bool {
        switch engine.traits.kind {
        case .numberPad, .decimalPad: true
        case .text, .url, .email, .number: false
        }
    }

    private func renderDictation(_ state: DictationState) {
        if dictation.isBusy {
            keyboard.preview.state = state
        }
        keyboard.dictationBar.apply(state, fullAccess: hasFullAccess)
        keyboard.showWords(state == .ready)
        keyboard.showPreview(dictation.isBusy, duration: DictationMotion.pillDuration(to: state, reduceMotion: UIAccessibility.isReduceMotionEnabled))
    }

    private func render() {
        let traits = engine.traits
        let height: CGFloat
        switch traits.kind {
        case .numberPad, .decimalPad:
            // The number pad covers the dictation controls.
            dictation.reset()
            let metrics = NumberPadMetrics(keyboard: keyboard.metrics)
            numberPad.update(
                metrics: metrics,
                decimalSeparator: traits.kind == .decimalPad ? Locale.current.decimalSeparator ?? "." : nil,
                needsGlobe: needsInputModeSwitchKey
            )
            keyboard.showNumberPad(numberPad)
            height = metrics.height
        case .text, .url, .email, .number:
            keyboard.hideNumberPad()
            let typing = searching ? searchEngine : engine
            let state = KeysState(
                layer: typing.layer,
                shift: typing.shift,
                returnKey: traits.returnKey,
                returnEnabled: searching || !traits.returnNeedsText || textDocumentProxy.hasText,
                needsGlobe: needsInputModeSwitchKey,
                search: searching,
                // As Apple's, the search hides the emoji key while letters show and the query has text.
                emojiKey: !searching || typing.layer != .letters || query.text.isEmpty
            )
            keyboard.keys.update(metrics: keyboard.metrics, state: state)
            keyboard.keys.letterOdds = typing.letterOdds
            let clipboardInBar = barClipboard
            keyboard.bar.show(engine.suggestions, clipboard: clipboardInBar)
            if clipboardInBar == nil, keyboard.showsClipboard {
                hideClipboard()
            }
            height = keyboard.height(heightSetting: heightAsk?.setting ?? keyboard.metrics.heightSetting)
        }
        if heightConstraint?.constant != height {
            heightConstraint?.constant = height
        }
    }

    /// The user can turn clipboard history on or off in the app while the keyboard is off screen.
    private func updateClipboard() {
        guard hasFullAccess, SharedSetting.clipboardHistory.isOn, let store = ClipboardStore() else {
            clipboard = nil
            return
        }
        guard clipboard == nil else { return }
        // The keyboard reads no copy that is new while a password, code or card field has focus.
        let clipboard = KeyboardClipboard(store: store) { [weak self] in self?.textDocumentProxy.takesSecrets ?? true }
        clipboard.onChange = { [weak self] in self?.clipboardDidChange() }
        self.clipboard = clipboard
    }

    private var fieldContentType: UITextContentType? {
        textDocumentProxy.textContentType ?? nil
    }

    /// Password, code and card fields show no clipboard.
    private var barClipboard: SuggestionBar.Clipboard? {
        guard let clipboard, !textDocumentProxy.takesSecrets else { return nil }
        return SuggestionBar.Clipboard(offer: clipboard.offer)
    }

    private func clipboardDidChange() {
        render()
        if keyboard.showsClipboard, let clipboard {
            clipboardPanel.show(clipboard.history)
        }
    }

    private func showClipboard() {
        guard let clipboard else { return }
        clipboard.opened()
        clipboardPanel.show(clipboard.history)
        keyboard.showClipboard(clipboardPanel)
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    private func hideClipboard() {
        keyboard.hideClipboard()
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    private func insert(_ clip: Clip) {
        dictation.typed()
        clipboard?.dismissOffer()
        engine.insert(clip.text)
    }

    private func makeClipboardPanel() -> ClipboardPanel {
        let panel = ClipboardPanel()
        panel.onPick = { [weak self] clip in
            guard let self else { return }
            feedback.keyDown()
            insert(clip)
            hideClipboard()
        }
        panel.onPin = { [weak self] clip in self?.clipboard?.pin(clip) }
        panel.onUnpin = { [weak self] clip in self?.clipboard?.unpin(clip) }
        panel.onDelete = { [weak self] clip in self?.clipboard?.delete(clip) }
        panel.onLetters = { [weak self] in self?.hideClipboard() }
        return panel
    }

    private func makeNumberPad() -> NumberPadView {
        let pad = NumberPadView()
        pad.onAction = { [weak self] action in self?.perform(action) }
        pad.onKeyDown = { [weak self] in self?.feedback.keyDown() }
        return pad
    }

    private func makeEmojiPanel() -> EmojiPanel {
        let panel = EmojiPanel()
        panel.onEmoji = { [weak self] emoji in
            self?.feedback.keyDown()
            self?.clipboard?.dismissOffer()
            self?.engine.insert(emoji)
        }
        panel.onDelete = { [weak self] wholeWord in
            self?.feedback.keyDown()
            self?.clipboard?.dismissOffer()
            if wholeWord {
                self?.engine.deleteWordBackward()
            } else {
                self?.engine.deleteBackward()
            }
        }
        panel.onLetters = { [weak self] in
            self?.keyboard.hideEmoji()
            self?.render()
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
        }
        panel.onSearch = { [weak self] in self?.beginSearch() }
        return panel
    }

    /// The editor covers the keys while the field is the app's Keyboard height field, until Done.
    private func setHeightEditing(_ editing: Bool) {
        guard editing != keyboard.showsHeightEditor else { return }
        if editing {
            endSearch()
            keyboard.showHeightEditor(heightEditor)
        } else {
            keyboard.hideHeightEditor()
        }
        render()
    }

    private func heightSettingChanged() {
        if let ask = heightAsk, CACurrentMediaTime() < ask.deadline { return }
        askForNextHeight()
    }

    /// Ends the wait for iOS, and asks it for the editor's setting.
    private func askForNextHeight() {
        heightAsk = nil
        let setting = heightEditor.heightSetting
        if setting != keyboard.metrics.heightSetting {
            heightAsk = (setting, view.bounds.height, CACurrentMediaTime() + Self.heightWait)
        }
        render()
    }

    private func makeHeightEditor() -> KeyboardHeightEditor {
        let editor = KeyboardHeightEditor()
        editor.onHeightSettingChange = { [weak self] in self?.heightSettingChanged() }
        editor.onDone = { [weak self] in
            self?.setHeightEditing(false)
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
        }
        return editor
    }

    private func makeSearchView() -> EmojiSearchView {
        let view = EmojiSearchView()
        view.onPick = { [weak self] emoji in
            guard let self else { return }
            feedback.keyDown()
            frequent.remember(emoji)
            clipboard?.dismissOffer()
            engine.insert(emoji)
        }
        view.field.onClear = { [weak self] in
            guard let self else { return }
            query.clear()
            searchEngine.contextDidChange()
        }
        return view
    }
}
