import SuniyeTyping
import UIKit

final class KeyboardViewController: UIInputViewController {
    private let keyboard = KeyboardView()
    private lazy var target = ProxyTarget(proxy: textDocumentProxy)
    private let lexicon = SystemLexicon()
    private lazy var engine = TypingEngine(target: target, lexicon: lexicon)
    private lazy var emojiPanel = makeEmojiPanel()
    private lazy var numberPad = makeNumberPad()
    private lazy var feedback = KeyFeedback(view: view)
    private var heightConstraint: NSLayoutConstraint?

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
        keyboard.keys.onKeyDown = { [weak self] in self?.feedback.keyDown() }
        keyboard.bar.onPick = { [weak self] suggestion in self?.engine.pick(suggestion) }
        engine.onChange = { [weak self] in self?.render() }
        Task {
            lexicon.load(await requestSupplementaryLexicon())
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyAppearance()
        engine.begin(FieldTraits(textDocumentProxy))
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        feedback.prepare()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        keyboard.cancelTouches()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        updateMetrics()
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        applyAppearance()
        let traits = FieldTraits(textDocumentProxy)
        if traits != engine.traits {
            engine.begin(traits)
        } else {
            engine.contextDidChange()
        }
    }

    private func updateMetrics() {
        let width = view.bounds.width
        guard width > 0, let screen = view.window?.windowScene?.screen.bounds.size else { return }
        let metrics = KeyboardMetrics(
            width: width,
            screenLength: max(screen.width, screen.height),
            landscape: traitCollection.verticalSizeClass == .compact
        )
        guard metrics != keyboard.metrics else { return }
        keyboard.metrics = metrics
        render()
    }

    /// A field can ask for a dark keyboard in light mode, or the other way round.
    private func applyAppearance() {
        let style: UIUserInterfaceStyle = switch textDocumentProxy.keyboardAppearance {
        case .dark?: .dark
        case .light?: .light
        default: .unspecified
        }
        if view.overrideUserInterfaceStyle != style {
            view.overrideUserInterfaceStyle = style
        }
    }

    private func perform(_ action: KeyAction) {
        switch action {
        case .type(let key): engine.type(key)
        case .typeAccent(let character, let key): engine.typeAccent(character, from: key)
        case .shiftDown: engine.pressShift()
        case .shiftUp: engine.releaseShift()
        case .delete: engine.deleteBackward()
        case .deleteWord: engine.deleteWordBackward()
        case .show(let layer): engine.show(layer)
        case .space: engine.space()
        case .returnKey: engine.returnKey()
        case .emoji: keyboard.showEmoji(emojiPanel)
        case .moveCursor(let characters): engine.moveCursor(by: characters)
        case .nextKeyboard(let view, let event):
            if let event { handleInputModeList(from: view, with: event) }
        }
    }

    private func render() {
        let traits = engine.traits
        let height: CGFloat
        switch traits.kind {
        case .numberPad, .decimalPad:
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
            let state = KeysState(
                layer: engine.layer,
                shift: engine.shift,
                returnKey: traits.returnKey,
                returnEnabled: !traits.returnNeedsText || textDocumentProxy.hasText,
                needsGlobe: needsInputModeSwitchKey
            )
            keyboard.keys.update(metrics: keyboard.metrics, state: state)
            keyboard.bar.show(engine.suggestions)
            height = keyboard.metrics.height
        }
        if heightConstraint?.constant != height {
            heightConstraint?.constant = height
        }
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
            self?.engine.insert(emoji)
        }
        panel.onDelete = { [weak self] wholeWord in
            self?.feedback.keyDown()
            if wholeWord {
                self?.engine.deleteWordBackward()
            } else {
                self?.engine.deleteBackward()
            }
        }
        panel.onLetters = { [weak self] in self?.keyboard.hideEmoji() }
        return panel
    }
}
