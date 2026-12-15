import SuniyeTyping
import UIKit

/// What a touch on the keys asks the keyboard to do.
enum KeyAction {
    case type(String)
    case typeAccent(String, key: String)
    case shiftDown
    case shiftUp
    case delete
    case deleteWord
    case show(TypingEngine.Layer)
    case space
    case returnKey
    case emoji
    case moveCursor(Int)
    /// The view must be the one that gets the touches: the system ignores a globe tap
    /// reported for a key's own view.
    case nextKeyboard(UIView, UIEvent?)

    /// The key changes the text. Shift, the pages, the emoji key, the cursor and the globe do not.
    var edits: Bool {
        switch self {
        case .type, .typeAccent, .delete, .deleteWord, .space, .returnKey: true
        case .shiftDown, .shiftUp, .show, .emoji, .moveCursor, .nextKeyboard: false
        }
    }
}

/// What the keys show.
struct KeysState: Equatable {
    var layer: TypingEngine.Layer = .letters
    var shift: TypingEngine.Shift = .off
    var returnKey: FieldTraits.ReturnKey = .default
    var returnEnabled = true
    var needsGlobe = false
    /// The keys type into the emoji search: Apple's blue check key ends it, in place of return.
    var search = false
    /// The emoji key. Without it, the page key takes its room.
    var emojiKey = true
}

/// The rows of keys. One view tracks every touch except the globe's, so a press goes to the
/// nearest key or, near the border of two letters, to the likelier one, a second finger finishes
/// the first key, and a finger can slide between keys before it lifts.
final class KeysView: UIView {
    var onAction: ((KeyAction) -> Void)?
    /// Every key press.
    var onKeyDown: (() -> Void)?
    /// How likely each letter is to come next. A touch near the border of two letters goes to the
    /// likelier one.
    var letterOdds = NextLetterOdds.even
    /// Pop-ups draw here, so the top row's balloon can cover the bar.
    weak var overlay: UIView?
    /// A press shows the key in a balloon above the finger. Without it, the key darkens, and it
    /// stays dark under the accent panel.
    var showsCharacterPreview = true {
        didSet {
            guard showsCharacterPreview != oldValue else { return }
            for cap in caps {
                if case .character = cap.kind { cap.setColors(resting: KeyboardTheme.key, held: heldColor(for: cap.kind)) }
            }
        }
    }

    /// The top-row letters show the digits 1 to 0, and a long press offers the digit first.
    var showsTopRowNumbers = true {
        didSet {
            if showsTopRowNumbers != oldValue { applyLabels() }
        }
    }

    private(set) var metrics = KeyboardMetrics.initial
    private(set) var state = KeysState()
    private var caps: [KeyCap] = []
    private var rows: [[KeyCap]] = [[], [], [], []]
    private var touchesInProgress: [Press] = []
    private let globeTouches = GlobeTouchView()

    /// One finger on the keys.
    private final class Press {
        let touch: UITouch
        var cap: KeyCap?
        var popup: KeyPopup?
        var accents: AccentPanel?
        var timer: Task<Void, Never>?
        var committed = false
        /// Set while the space bar moves the cursor.
        var cursorAnchor: CGFloat?
        /// The finger went down on "123" or "ABC": a character typed on release goes back to letters.
        var fromLayerKey = false
        /// The finger can slide to another key: the character key under it on release is typed.
        var slides = false
        /// The finger holds shift down. It lets go of shift when it lifts or slides off the key.
        var holdsShift = false
        /// The letter under the finger when it went down, while the letter odds give the finger
        /// a letter near it and the finger stays within `slideSlack` of it. A long press opens
        /// the panel of this letter.
        var landed: KeyCap?

        init(touch: UITouch) {
            self.touch = touch
        }
    }

    private static let cursorStep: CGFloat = 9
    private static let slideSlack: CGFloat = 12.5
    private static let oddsReach: CGFloat = 5
    private static let oddsPerPoint = 0.8

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
        globeTouches.onEvent = { [weak self] view, event in self?.onAction?(.nextKeyboard(view, event)) }
        globeTouches.onHeld = { [weak self] held in
            guard let self else { return }
            if held {
                touchesInProgress.forEach(commit)
                onKeyDown?()
            }
            globe?.isHeld = held
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        roundKeyEdges()
        guard let globe else { return }
        // The area that `cap(at:)` gives the globe: half of each gap beside it, from halfway
        // between the last two rows down to the bottom.
        let m = metrics
        let top = rowBottom(bottomRow - 1)
        globeTouches.frame = CGRect(x: globe.frame.minX - m.gap / 2, y: top, width: globe.frame.width + m.gap, height: max(bounds.height - top, 0))
    }

    /// As Apple's, each key edge goes on the nearest screen pixel, so edges stay sharp and keys of
    /// one width can differ by a pixel.
    private func roundKeyEdges() {
        let scale = traitCollection.displayScale
        guard scale > 0, window != nil else { return }
        let origin = convert(CGPoint.zero, to: nil)
        func onPixel(_ value: CGFloat, from start: CGFloat) -> CGFloat {
            (start + value).onPixel(scale: scale) - start
        }
        for cap in caps {
            let exact = cap.exactFrame
            let minX = onPixel(exact.minX, from: origin.x)
            let maxX = onPixel(exact.maxX, from: origin.x)
            let minY = onPixel(exact.minY, from: origin.y)
            let maxY = onPixel(exact.maxY, from: origin.y)
            cap.frame = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            cap.setNeedsLayout()
        }
    }

    private var bottomRow: Int { rows.count - 1 }

    private var globe: KeyCap? {
        rows[bottomRow].first { $0.kind == .nextKeyboard }
    }

    var returnKey: KeyCap? {
        rows[bottomRow].first { $0.kind == .returnKey }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(metrics: KeyboardMetrics, state: KeysState) {
        guard metrics != self.metrics || state != self.state || caps.isEmpty else { return }
        let rebuild = metrics != self.metrics || state.layer != self.state.layer || state.needsGlobe != self.state.needsGlobe
            || state.emojiKey != self.state.emojiKey || caps.isEmpty
        self.metrics = metrics
        self.state = state
        if rebuild {
            build()
        } else {
            applyLabels()
        }
    }

    // MARK: - Layout

    private func build() {
        caps.forEach { $0.removeFromSuperview() }
        caps = []
        let m = metrics
        let characterRows = KeyboardLayout.rows(for: state.layer, currency: .system, numberRow: m.numberRow)
        rows = Array(repeating: [], count: characterRows.count + 1)
        let shiftRow = characterRows.count - 1
        for row in 0..<shiftRow {
            let keys = characterRows[row]
            let x0 = m.rowStart(keys: keys.count)
            for (index, key) in keys.enumerated() {
                add(.character(key), x: x0 + CGFloat(index) * m.pitch, width: m.letterWidth, row: row)
            }
        }
        add(state.layer == .letters ? .shift : .moreSymbols, x: m.side, width: m.modifierWidth, row: shiftRow)
        let shiftRowKeys = characterRows[shiftRow]
        if state.layer == .letters {
            let x0 = m.rowStart(keys: shiftRowKeys.count)
            for (index, key) in shiftRowKeys.enumerated() {
                add(.character(key), x: x0 + CGFloat(index) * m.pitch, width: m.letterWidth, row: shiftRow)
            }
        } else {
            let x0 = m.rowStart(keys: 7)
            for (index, key) in shiftRowKeys.enumerated() {
                add(.character(key), x: x0 + CGFloat(index) * (m.punctuationWidth + m.gap), width: m.punctuationWidth, row: shiftRow)
            }
        }
        add(.delete, x: m.width - m.side - m.modifierWidth, width: m.modifierWidth, row: shiftRow)

        if m.landscape {
            buildTurnedBottomRow()
        } else {
            buildBottomRow()
        }
        if globe == nil {
            globeTouches.removeFromSuperview()
        } else {
            addSubview(globeTouches)
        }
        applyLabels()
        remapPresses()
        // A touch can read the new keys before the next layout pass.
        roundKeyEdges()
        setNeedsLayout()
    }

    private func buildBottomRow() {
        let m = metrics
        var x = m.side
        let layerWidth = state.emojiKey ? m.blockWidth : 2 * m.blockWidth + m.gap
        add(.layer, x: x, width: layerWidth, row: bottomRow)
        x += layerWidth + m.gap
        if state.needsGlobe {
            add(.nextKeyboard, x: x, width: m.blockWidth, row: bottomRow)
            x += m.blockWidth + m.gap
        }
        if state.emojiKey {
            add(.emoji, x: x, width: m.blockWidth, row: bottomRow)
            x += m.blockWidth + m.gap
        }
        let returnX = m.width - m.side - m.returnWidth
        add(.space, x: x, width: returnX - m.gap - x, row: bottomRow)
        add(.returnKey, x: returnX, width: m.returnWidth, row: bottomRow)
    }

    /// Turned, Apple's row 4 keeps row 1's columns: one letter each for the page key, the globe
    /// and emoji, space up to i, and return over o and p.
    private func buildTurnedBottomRow() {
        let m = metrics
        var column = 0
        let layerColumns = state.emojiKey ? 1 : 2
        add(.layer, x: m.columnX(column), width: CGFloat(layerColumns) * m.pitch - m.gap, row: bottomRow)
        column += layerColumns
        if state.needsGlobe {
            add(.nextKeyboard, x: m.columnX(column), width: m.letterWidth, row: bottomRow)
            column += 1
        }
        if state.emojiKey {
            add(.emoji, x: m.columnX(column), width: m.letterWidth, row: bottomRow)
            column += 1
        }
        let returnX = m.columnX(8)
        add(.space, x: m.columnX(column), width: returnX - m.gap - m.columnX(column), row: bottomRow)
        add(.returnKey, x: returnX, width: m.width - m.side - returnX, row: bottomRow)
    }

    private func add(_ kind: KeyKind, x: CGFloat, width: CGFloat, row: Int) {
        let cap = KeyCap(kind: kind, heldColor: heldColor(for: kind))
        cap.exactFrame = CGRect(x: x, y: metrics.rowY(row) - frameTop, width: width, height: metrics.keyHeight)
        cap.frame = cap.exactFrame
        addSubview(cap)
        caps.append(cap)
        rows[row].append(cap)
    }

    private func heldColor(for kind: KeyKind) -> UIColor {
        switch kind {
        case .space: KeyboardTheme.spaceHeld
        case .character: showsCharacterPreview ? KeyboardTheme.keyHeld : KeyboardTheme.keyPressed
        default: KeyboardTheme.functionHeld
        }
    }

    /// The keys view starts below the bar; key rows are measured from the keyboard's top.
    private var frameTop: CGFloat { metrics.barHeight }
    /// Apple's 19 pt icons, at the keyboard height setting.
    private var iconSize: CGFloat { 19 * metrics.scale }

    private func applyLabels() {
        let upper = state.shift != .off
        let scale = metrics.scale
        for cap in caps {
            switch cap.kind {
            case .character(let key):
                let letter = key.first?.isLetter == true
                let text = shown(key)
                let style = letter ? (upper ? Self.keycapStyle : Self.lowerStyle) : Self.largeSymbolStyles[key] ?? Self.keycapStyle
                cap.setText(Self.keyFaces[text] ?? text, font: KeyboardTheme.keycap(size: style.size * metrics.glyphScale, caseForms: style.caseForms), offset: (metrics.landscape ? style.turnedOffset : style.offset) * scale)
                cap.setHint(topRowDigit(for: key), font: KeyboardTheme.keycap(size: 11 * metrics.glyphScale, caseForms: false))
                cap.accessibilityLabel = text
            case .shift:
                let name = switch state.shift {
                case .off: "shift"
                case .on: "shift.fill"
                case .locked: "capslock.fill"
                }
                cap.setSymbol(name, pointSize: iconSize, offset: CGVector(dx: metrics.landscape ? 0.1 : -0.57, dy: -0.11).scaled(by: scale))
                cap.accessibilityLabel = state.shift == .locked ? String(localized: "Caps lock") : String(localized: "Shift")
                cap.accessibilityValue = state.shift == .off ? nil : String(localized: "On")
            case .moreSymbols:
                if state.layer == .numbers {
                    cap.setText("#+=", font: KeyboardTheme.gradedKeycap(size: 15 * scale), offset: (metrics.landscape ? -5.0 / 3 : -4.0 / 3) * scale)
                } else {
                    cap.setText("123", font: KeyboardTheme.keycap(size: 16 * scale), offset: (metrics.landscape ? -1 : -2.0 / 3) * scale)
                }
                cap.accessibilityLabel = state.layer == .numbers ? String(localized: "More symbols") : String(localized: "Numbers")
            case .delete:
                cap.setSymbol("delete.left", pointSize: iconSize, offset: CGVector(dx: metrics.landscape ? 0.08 : 0.75, dy: -0.11).scaled(by: scale))
                cap.accessibilityLabel = String(localized: "Delete")
            case .layer:
                // Turned, Apple draws "123" smaller and keeps "ABC" at its upright size.
                let numbers = state.layer == .letters
                cap.setText(numbers ? "123" : "ABC", font: KeyboardTheme.keycap(size: (numbers && metrics.landscape ? 16 : 19) * scale), offset: (metrics.landscape ? -2.0 / 3 : -1) * scale)
                cap.accessibilityLabel = numbers ? String(localized: "Numbers") : String(localized: "Letters")
            case .nextKeyboard:
                cap.setSymbol("globe", pointSize: iconSize)
                cap.accessibilityLabel = String(localized: "Next keyboard")
            case .emoji:
                cap.setSymbol("face.smiling", preferring: "emoji.face.grinning", pointSize: iconSize, offset: CGVector(dx: metrics.landscape ? 0.16 : 0.49, dy: -0.65).scaled(by: scale))
                cap.accessibilityLabel = String(localized: "Emoji")
            case .space:
                cap.setText("", font: .systemFont(ofSize: 16))
                cap.accessibilityLabel = String(localized: "Space")
            case .returnKey:
                applyReturnLabel(cap)
            }
        }
    }

    private func applyReturnLabel(_ cap: KeyCap) {
        let face = Self.returnFace(state.search ? .done : state.returnKey)
        let enabled = state.returnEnabled
        let ink: UIColor = !enabled ? KeyboardTheme.disabledInk : (face.blue ? .white : KeyboardTheme.ink)
        cap.setColors(
            resting: face.blue && enabled ? KeyboardTheme.primaryKey : KeyboardTheme.key,
            held: face.blue && enabled ? KeyboardTheme.primaryKey.withAlphaComponent(0.8) : heldColor(for: .returnKey)
        )
        let offset = (metrics.landscape ? face.turnedOffset ?? face.offset : face.offset).scaled(by: metrics.scale)
        cap.setSymbol(face.symbol, pointSize: iconSize, weight: face.weight, offset: offset, color: ink)
        cap.accessibilityLabel = face.name
        cap.accessibilityTraits = enabled ? .keyboardKey : [.keyboardKey, .notEnabled]
    }

    /// How Apple's return key looks for a return type: its icon, the icon's offset from the key's
    /// center, and whether the key is blue.
    private struct ReturnFace {
        let symbol: String
        var weight = UIImage.SymbolWeight.regular
        let offset: CGVector
        /// Where Apple moves the icon when the keyboard turns, if it does.
        var turnedOffset: CGVector?
        var blue = true
        let name: String
    }

    private static func returnFace(_ key: FieldTraits.ReturnKey) -> ReturnFace {
        switch key {
        case .default: ReturnFace(symbol: "return.left", offset: CGVector(dx: 0.19, dy: -0.6), blue: false, name: String(localized: "Return"))
        case .go: ReturnFace(symbol: "arrow.right", offset: CGVector(dx: 0.1, dy: -1.6), name: String(localized: "Go"))
        case .join: ReturnFace(symbol: "arrow.right", offset: CGVector(dx: 0.1, dy: -1.6), name: String(localized: "Join"))
        case .route: ReturnFace(symbol: "arrow.right", offset: CGVector(dx: 0.1, dy: -1.6), name: String(localized: "Route"))
        case .search: ReturnFace(symbol: "magnifyingglass", offset: CGVector(dx: 0.19, dy: -1.6), name: String(localized: "Search"))
        case .send: ReturnFace(symbol: "arrow.up", offset: CGVector(dx: 0.19, dy: -1.6), name: String(localized: "Send"))
        case .done: ReturnFace(symbol: "checkmark", offset: CGVector(dx: 0.1, dy: -1.6), name: String(localized: "Done"))
        case .emergencyCall:
            ReturnFace(symbol: "phone", offset: CGVector(dx: 0.19, dy: 6.33), turnedOffset: CGVector(dx: 0.19, dy: 3.9), name: String(localized: "Emergency call"))
        // Apple's chevron matches no system symbol. This one has its stroke weight.
        case .next: ReturnFace(symbol: "chevron.right", weight: .light, offset: CGVector(dx: -0.98, dy: -1.6), blue: false, name: String(localized: "Next"))
        case .continue: ReturnFace(symbol: "chevron.right", weight: .light, offset: CGVector(dx: -0.98, dy: -1.6), blue: false, name: String(localized: "Continue"))
        }
    }

    /// Key glyph sizes and vertical offsets, fitted to Apple's keys. Turned, the size scales by the
    /// metrics' glyph scale, and the offset is a separate fit: Apple's turned glyphs do not keep the
    /// upright offsets scaled. The keyboard height setting scales both.
    private struct GlyphStyle {
        let size: CGFloat
        let offset: CGFloat
        let turnedOffset: CGFloat
        let caseForms: Bool

        init(_ size: CGFloat, _ offset: CGFloat, turned turnedOffset: CGFloat, caseForms: Bool = true) {
            self.size = size
            self.offset = offset
            self.turnedOffset = turnedOffset
            self.caseForms = caseForms
        }
    }

    private static let lowerStyle = GlyphStyle(25, -7.0 / 3, turned: -2)
    /// Capitals, digits and most symbols: Apple draws them at one size on one baseline.
    private static let keycapStyle = GlyphStyle(23, -5.0 / 3, turned: -2.0 / 3)
    /// The symbols that Apple draws larger.
    private static let largeSymbolStyles: [String: GlyphStyle] = [
        ".": GlyphStyle(25.5, 1.0 / 3, turned: 4.0 / 3), ",": GlyphStyle(26.5, 0, turned: 1.0 / 3),
        ":": GlyphStyle(26.5, 2.0 / 3, turned: 4.0 / 3), "_": GlyphStyle(26.5, 0, turned: 2.0 / 3),
        "#": GlyphStyle(27, -2, turned: -1, caseForms: false),
    ]

    /// Apple's balloon shows these in their plain forms and every other glyph in its case form.
    private static let balloonPlainForms: Set<String> = ["<", "•"]

    /// Apple's keys show the straight quotes as slanted marks. The keys still type the straight quotes.
    private static let keyFaces = ["'": "\u{2019}", "\"": "\u{201D}"]

    /// The digit that a top-row letter shows and offers first on a long press. The number row
    /// makes it unneeded.
    private func topRowDigit(for key: String) -> String? {
        guard showsTopRowNumbers, !metrics.numberRow, state.layer == .letters else { return nil }
        return KeyboardLayout.topRowDigit(for: key)
    }

    /// A letter in the case that shift gives it.
    private func shown(_ key: String) -> String {
        state.shift != .off && key.first?.isLetter == true ? key.uppercased() : key
    }

    // MARK: - Hit testing

    /// The key nearest to `point`. Rows split the space between them, and a key owns
    /// half of the gap on each side, so every point belongs to a key.
    private func cap(at point: CGPoint) -> KeyCap? {
        let row = (0..<bottomRow).first { point.y < rowBottom($0) } ?? bottomRow
        return rows[row].min { distance(point.x, $0.frame) < distance(point.x, $1.frame) }
    }

    /// Where the area of `row` ends and the area of the row below starts: halfway down the gap.
    private func rowBottom(_ row: Int) -> CGFloat {
        metrics.rowY(row) + metrics.keyHeight + metrics.rowGap / 2 - frameTop
    }

    private func distance(_ x: CGFloat, _ frame: CGRect) -> CGFloat {
        if x < frame.minX { return frame.minX - x }
        if x > frame.maxX { return x - frame.maxX }
        return 0
    }

    /// How far `point` is from the area that `cap(at:)` gives `cap`. The area spans the key's row
    /// and half of the gap on each side, and the outer keys of a row reach the sides.
    private func distance(from point: CGPoint, toAreaOf cap: KeyCap) -> CGFloat {
        guard let row = rows.firstIndex(where: { $0.contains { $0 === cap } }),
              let index = rows[row].firstIndex(where: { $0 === cap }) else { return .infinity }
        let keys = rows[row]
        let left = index > 0 ? (keys[index - 1].frame.maxX + cap.frame.minX) / 2 : -.infinity
        let right = index < keys.count - 1 ? (cap.frame.maxX + keys[index + 1].frame.minX) / 2 : .infinity
        let top = row > 0 ? rowBottom(row - 1) : -.infinity
        let bottom = row < bottomRow ? rowBottom(row) : .infinity
        let dx = max(left - point.x, 0, point.x - right)
        let dy = max(top - point.y, 0, point.y - bottom)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Whether a finger keeps its key at `point`: it must move `slideSlack` past the key's area
    /// before another key takes it, so a finger that rolls as it taps keeps its key. A letter the
    /// odds gave the finger keeps it only within `oddsReach`, until the finger slides `slideSlack`
    /// off the letter it landed on.
    private func keeps(_ press: Press, at point: CGPoint) -> Bool {
        guard let cap = press.cap else { return false }
        return distance(from: point, toAreaOf: cap) < (press.landed == nil ? Self.slideSlack : Self.oddsReach)
    }

    /// A letter whose area is less than `oddsReach` from `point` and whose log odds beat the letter
    /// under the touch by more than `oddsPerPoint` for each point of the distance. Of such letters,
    /// the one with the largest margin wins.
    private func likelierLetter(near point: CGPoint, than under: KeyCap) -> KeyCap? {
        guard let typed = Self.letter(on: under) else { return nil }
        var best: KeyCap?
        var bestMargin = 0.0
        for cap in caps where cap !== under {
            guard let letter = Self.letter(on: cap) else { continue }
            let reach = distance(from: point, toAreaOf: cap)
            guard reach < Self.oddsReach else { continue }
            let margin = letterOdds.logOdds(of: letter, over: typed) - Self.oddsPerPoint * Double(reach)
            if margin > bestMargin {
                best = cap
                bestMargin = margin
            }
        }
        return best
    }

    private static func letter(on cap: KeyCap) -> Character? {
        guard case .character(let key) = cap.kind, key.count == 1, let letter = key.first, letter.isLetter else { return nil }
        return letter
    }

    // MARK: - Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            // The odds for this touch must see the letters typed before it.
            touchesInProgress.forEach(commit)
            let point = touch.location(in: self)
            guard let under = cap(at: point) else { continue }
            let cap = likelierLetter(near: point, than: under) ?? under
            let press = Press(touch: touch)
            press.cap = cap
            press.landed = cap === under ? nil : under
            touchesInProgress.append(press)
            onKeyDown?()
            switch cap.kind {
            case .character:
                press.slides = true
                hold(press, on: cap)
            case .shift:
                press.slides = true
                press.holdsShift = true
                cap.isHeld = true
                onAction?(.shiftDown)
            case .delete:
                cap.isHeld = true
                onAction?(.delete)
                press.timer = DeleteRepeat.start { [weak self] wholeWord in
                    self?.onKeyDown?()
                    self?.onAction?(wholeWord ? .deleteWord : .delete)
                }
            case .layer:
                press.fromLayerKey = true
                press.slides = true
                onAction?(.show(state.layer == .letters ? .numbers : .letters))
                press.cap?.isHeld = true
            case .space:
                cap.isHeld = true
                scheduleCursorMode(press)
            case .moreSymbols, .emoji, .nextKeyboard:
                cap.isHeld = true
            case .returnKey:
                cap.isHeld = state.returnEnabled
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let press = press(for: touch) else { continue }
            let point = touch.location(in: self)
            if let anchor = press.cursorAnchor {
                let steps = Int((point.x - anchor) / Self.cursorStep)
                if steps != 0 {
                    press.cursorAnchor = anchor + CGFloat(steps) * Self.cursorStep
                    onAction?(.moveCursor(steps))
                }
                continue
            }
            if let accents = press.accents, let overlay {
                accents.select(x: touch.location(in: overlay).x)
                continue
            }
            if press.slides {
                if let landed = press.landed {
                    if !keeps(press, at: point) {
                        // A finger that leaves the letter the odds gave it goes back to the letter it landed on.
                        press.landed = nil
                        release(press)
                        press.cap = landed
                        hold(press, on: landed)
                    } else if distance(from: point, toAreaOf: landed) >= Self.slideSlack, let picked = press.cap {
                        // A finger that slides off the letter it landed on keeps the letter the odds gave it,
                        // and its long press starts again on that letter.
                        press.landed = nil
                        release(press)
                        hold(press, on: picked)
                    }
                }
                let under = cap(at: point)
                guard under !== press.cap, !keeps(press, at: point) else { continue }
                release(press)
                press.cap = nil
                switch under?.kind {
                case .character?:
                    press.cap = under
                    if let under { hold(press, on: under) }
                case .layer? where press.fromLayerKey:
                    press.cap = under
                    under?.isHeld = true
                default:
                    releaseShift(press)
                }
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let press = press(for: touch) else { continue }
            remove(press)
            press.timer?.cancel()
            let cap = press.cap
            let point = touch.location(in: self)
            switch cap?.kind {
            case .character(let key):
                if !press.committed {
                    onAction?(typing(press, key: key))
                }
                release(press)
                if press.fromLayerKey {
                    onAction?(.show(.letters))
                }
            case .space:
                if press.cursorAnchor != nil {
                    setGlyphsVisible(true)
                } else if !press.committed, keeps(press, at: point) {
                    onAction?(.space)
                }
            case .returnKey:
                if !press.committed, state.returnEnabled, keeps(press, at: point) { onAction?(.returnKey) }
            case .emoji:
                if keeps(press, at: point) { onAction?(.emoji) }
            case .moreSymbols:
                if keeps(press, at: point) { onAction?(.show(state.layer == .numbers ? .symbols : .numbers)) }
            case .shift, .delete, .layer, .nextKeyboard, nil:
                break
            }
            if press.holdsShift {
                // Keys that went down while shift was down act now, with shift.
                for other in touchesInProgress where other.accents == nil {
                    commit(other)
                }
                releaseShift(press)
            }
            cap?.isHeld = false
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let press = press(for: touch) else { continue }
            remove(press)
            end(press)
        }
    }

    /// Ends every press without typing, for a keyboard that leaves the screen with fingers down.
    func cancelPresses() {
        touchesInProgress.forEach(end)
        touchesInProgress = []
        globe?.isHeld = false
    }

    /// The keys that are down act now, as when another finger comes down, and their presses end.
    func commitPresses() {
        touchesInProgress.forEach(commit)
        cancelPresses()
    }

    private func press(for touch: UITouch) -> Press? {
        touchesInProgress.first { $0.touch === touch }
    }

    private func remove(_ press: Press) {
        touchesInProgress.removeAll { $0 === press }
    }

    /// Ends a press without typing.
    private func end(_ press: Press) {
        releaseShift(press)
        release(press)
        if press.cursorAnchor != nil {
            setGlyphsVisible(true)
        }
    }

    /// A press shows the balloon or darkens the key, and a long press offers accents.
    private func hold(_ press: Press, on cap: KeyCap) {
        guard case .character(let key) = cap.kind, let overlay else { return }
        let text = shown(key)
        if showsCharacterPreview {
            let font = KeyboardTheme.keycap(size: 38 * metrics.glyphScale, caseForms: !Self.balloonPlainForms.contains(text))
            let popup = KeyPopup(text: Self.keyFaces[text] ?? text, font: font, key: convert(cap.frame, to: overlay), scale: metrics.scale, in: overlay)
            overlay.addSubview(popup)
            press.popup = popup
        }
        cap.isHeld = true
        press.timer?.cancel()
        press.timer = Task { [weak self, weak press] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self, let press, press.cap === cap else { return }
            self.showAccents(for: press)
        }
    }

    private func showAccents(for press: Press) {
        guard let picked = press.cap, let overlay else { return }
        let cap = press.landed ?? picked
        guard let list = longPressList(for: cap) else { return }
        picked.isHeld = false
        press.cap = cap
        press.landed = nil
        press.popup?.removeFromSuperview()
        press.popup = nil
        let font = KeyboardTheme.keycap(size: 21.5 * metrics.glyphScale)
        let panel = AccentPanel(list: list, font: font, key: convert(cap.frame, to: overlay), scale: metrics.scale, in: overlay)
        overlay.addSubview(panel)
        press.accents = panel
        cap.isHeld = !showsCharacterPreview
    }

    /// The panel that a long press on `cap` opens: the top-row digit first, then the accents.
    private func longPressList(for cap: KeyCap) -> AccentList? {
        guard case .character(let key) = cap.kind else { return nil }
        let text = shown(key)
        let currency = state.layer == .numbers && key == CurrencySigns.system.main
        let accents = SystemAccents.current.list(for: text, currency: currency)
        return topRowDigit(for: key).map { AccentList(digit: $0, key: text, list: accents) } ?? accents
    }

    private func releaseShift(_ press: Press) {
        guard press.holdsShift else { return }
        press.holdsShift = false
        onAction?(.shiftUp)
    }

    private func release(_ press: Press) {
        press.timer?.cancel()
        press.popup?.removeFromSuperview()
        press.popup = nil
        press.accents?.removeFromSuperview()
        press.accents = nil
        press.cap?.isHeld = false
    }

    /// What a character press types: the character picked on its accent panel, or its key.
    private func typing(_ press: Press, key: String) -> KeyAction {
        press.accents.map { .typeAccent($0.selectedText, key: key) } ?? .type(key)
    }

    /// A second finger came down: the first finger's key acts now, so keys act in the order they went down.
    private func commit(_ press: Press) {
        guard !press.committed, let cap = press.cap else { return }
        switch cap.kind {
        case .character(let key):
            let action = typing(press, key: key)
            press.committed = true
            press.slides = false
            press.fromLayerKey = false
            release(press)
            onAction?(action)
            releaseShift(press)
        case .space where press.cursorAnchor == nil:
            press.committed = true
            press.timer?.cancel()
            onAction?(.space)
        case .returnKey where state.returnEnabled:
            press.committed = true
            onAction?(.returnKey)
        default:
            break
        }
    }

    private func scheduleCursorMode(_ press: Press) {
        press.timer = Task { [weak self, weak press] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, let press else { return }
            press.cursorAnchor = press.touch.location(in: self).x
            self.setGlyphsVisible(false)
        }
    }

    private func setGlyphsVisible(_ visible: Bool) {
        for cap in caps {
            cap.showsGlyph = visible
        }
    }

    /// After the keys are rebuilt, a finger still down keeps its key, and the letter it landed on,
    /// if the new keys have them. Keys match by kind, not by the point under the finger, because a
    /// finger can hold a key that it is outside of.
    private func remapPresses() {
        for press in touchesInProgress {
            press.landed = press.landed.flatMap(rebuilt)
            guard let old = press.cap else { continue }
            if let new = rebuilt(old) {
                press.cap = new
                new.isHeld = old.isHeld
            } else {
                release(press)
                press.cap = nil
                press.landed = nil
            }
        }
    }

    private func rebuilt(_ cap: KeyCap) -> KeyCap? {
        caps.first { $0.kind == cap.kind }
    }
}

private extension CGVector {
    func scaled(by factor: CGFloat) -> CGVector { CGVector(dx: dx * factor, dy: dy * factor) }
}
