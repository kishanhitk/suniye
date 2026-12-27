// ui: reads and presses the windows of one app through the accessibility API. For a disposable machine.
import AppKit
import ApplicationServices

setvbuf(stdout, nil, _IOLBF, 0)

func fail(_ text: String, _ code: Int32 = 1) -> Never {
    print(text)
    exit(code)
}

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func string(_ element: AXUIElement, _ name: String) -> String? {
    let value = attribute(element, name)
    let text = value as? String ?? (value as? NSAttributedString)?.string ?? (value as? NSNumber)?.stringValue
    return text?.isEmpty == false ? text : nil
}

func children(_ element: AXUIElement) -> [AXUIElement] { attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func role(_ element: AXUIElement) -> String { string(element, kAXRoleAttribute) ?? "?" }

let nameAttributes = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXIdentifierAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute]
func names(_ element: AXUIElement) -> [String] { nameAttributes.compactMap { string(element, $0) } }

func application(_ pid: pid_t, timeout: Float = 10) -> AXUIElement {
    let element = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(element, timeout)
    return element
}

/// The elements of all windows and open menus, in reading order. The menu bar is left out.
func elements(_ pid: pid_t) -> [AXUIElement] {
    let app = application(pid)
    var roots = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    for kid in children(app) where role(kid) != "AXMenuBar" && !roots.contains(where: { CFEqual($0, kid) }) { roots.append(kid) }
    var found: [AXUIElement] = [], stack = Array(roots.reversed())
    while found.count < 20_000, let element = stack.popLast() {
        found.append(element)
        stack += children(element).reversed()
    }
    return found
}

let pressable: Set<String> = ["AXButton", "AXMenuItem", "AXMenuButton", "AXRadioButton", "AXCheckBox", "AXPopUpButton", "AXLink"]

/// A star at the end of the name, or at both ends, stands for any text.
func fits(_ text: String, _ name: String) -> Bool {
    guard name.hasSuffix("*") else { return text == name }
    return name.hasPrefix("*") ? text.contains(name.dropFirst().dropLast()) : text.hasPrefix(name.dropLast())
}

/// The nth enabled control with this name, in reading order. A click also goes to a text field, and to a dimmed one, as a user can click it.
func control(_ pid: pid_t, _ name: String, forClick: Bool, wait seconds: Double, nth: Int = 1, every pause: useconds_t = 250_000) -> AXUIElement? {
    let end = Date().addingTimeInterval(seconds)
    repeat {
        let matches = elements(pid).filter {
            let isField = forClick && role($0) == "AXTextField"
            guard isField || pressable.contains(role($0)) && attribute($0, kAXEnabledAttribute) as? Bool != false else { return false }
            return names($0).contains { fits($0, name) }
        }
        let found = matches.count >= nth ? matches[nth - 1] : nil
        if found != nil || Date() >= end { return found }
        usleep(pause)
    } while true
}

func printTexts(_ pid: pid_t) {
    for element in elements(pid) {
        let role = role(element), label = names(element).first
        switch role {
        case "AXStaticText", "AXHeading":
            if let text = string(element, kAXValueAttribute) ?? label { print(text) }
        case "AXTextField", "AXTextArea", "AXSearchField":
            print("[field \(string(element, kAXPlaceholderValueAttribute) ?? label ?? "")]\(attribute(element, kAXEnabledAttribute) as? Bool == false ? " (off)" : "") \(string(element, kAXValueAttribute) ?? "")")
        case "AXImage", "AXProgressIndicator":
            if let label { print("[\(role.dropFirst(2)) \(label)]") }
        case _ where pressable.contains(role):
            print("[\(role.dropFirst(2)) \(names(element).joined(separator: " | "))]\(attribute(element, kAXEnabledAttribute) as? Bool == false ? " (off)" : "")")
        case "AXWindow":
            print("--- window \(label ?? "")")
        default: break
        }
    }
}

func press(_ element: AXUIElement, _ name: String) {
    let status = AXUIElementPerformAction(element, kAXPressAction as CFString)
    // A press that opens a dialog or a menu reports an error although it acts.
    print("pressed \(name)\(status == .success ? "" : " (status \(status.rawValue))")")
}

/// What stands at this point of the screen: the accessibility element, and the windows over it, front first.
func printPoint(_ point: CGPoint) {
    var element: AXUIElement?, owner: pid_t = 0
    let status = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element)
    if let element {
        AXUIElementGetPid(element, &owner)
        print("the element there: \(NSRunningApplication(processIdentifier: owner)?.localizedName ?? "process \(owner)"), \(role(element)), \(names(element).joined(separator: " | "))")
    } else {
        print("no element there (status \(status.rawValue))")
    }
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in list {
        guard let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }), bounds.contains(point) else { continue }
        print("a window there: \(window[kCGWindowOwnerName as String] ?? "?"), layer \(window[kCGWindowLayer as String] ?? "?"), \(Int(bounds.width)) x \(Int(bounds.height))")
    }
}

func frame(_ element: AXUIElement) -> CGRect? {
    var point = CGPoint.zero, size = CGSize.zero
    guard let corner = attribute(element, kAXPositionAttribute), let extent = attribute(element, kAXSizeAttribute),
          AXValueGetValue(corner as! AXValue, .cgPoint, &point), AXValueGetValue(extent as! AXValue, .cgSize, &size) else { return nil }
    return CGRect(origin: point, size: size)
}

func mouse(_ type: CGEventType, _ place: CGPoint, button: CGMouseButton = .left, pause: UInt32 = 80_000) {
    guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: place, mouseButton: button) else { return }
    event.flags = []
    event.post(tap: .cghidEventTap)
    usleep(pause)
}

/// A real click of the mouse on the control, at this share of its width.
func click(_ element: AXUIElement, _ name: String, at share: Double) {
    guard let frame = frame(element) else { fail("no place of \(name)") }
    let place = CGPoint(x: frame.minX + frame.width * share, y: frame.midY)
    printPoint(place)
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] { mouse(type, place) }
    print("clicked \(name) at \(Int(place.x)), \(Int(place.y))")
}

/// Where this text stands on the screen: its words in a text view, else the control or the label that holds it.
func place(of text: String, in pid: pid_t, wait seconds: Double) -> CGPoint {
    let end = Date().addingTimeInterval(seconds)
    repeat {
        for element in elements(pid) {
            if role(element) == "AXTextArea", let value = string(element, kAXValueAttribute), let words = value.range(of: text) {
                let range = NSRange(words, in: value)
                var cfRange = CFRange(location: range.location, length: range.length), bounds: AnyObject?, rect = CGRect.zero
                if let argument = AXValueCreate(.cfRange, &cfRange),
                   AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString, argument, &bounds) == .success,
                   let bounds, AXValueGetValue(bounds as! AXValue, .cgRect, &rect), rect.width > 0 { return CGPoint(x: rect.midX, y: rect.midY) }
            } else if names(element).contains(where: { $0.contains(text) }), let frame = frame(element), frame.width > 0 {
                return CGPoint(x: frame.midX, y: frame.midY)
            }
        }
        usleep(250_000)
    } while Date() < end
    fail("no text \(text)")
}

/// Moves the pointer to the place, as a hand does: with some events near it.
func point(at place: CGPoint) {
    for offset in [30.0, 12, 4, 1, 0] { mouse(.mouseMoved, CGPoint(x: place.x - offset, y: place.y), pause: 40_000) }
}

func window(of pid: pid_t) -> AXUIElement {
    let windows = attribute(application(pid), kAXWindowsAttribute) as? [AXUIElement] ?? []
    guard let window = windows.first(where: { string($0, kAXSubroleAttribute) == kAXStandardWindowSubrole }) else { fail("no window") }
    return window
}

/// The enabled item of an open menu with this name. Open menus are children of the app besides its windows.
func menuItem(_ pid: pid_t, _ name: String, wait seconds: Double) -> AXUIElement? {
    let end = Date().addingTimeInterval(seconds), app = application(pid)
    repeat {
        let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        var stack = children(app).filter { kid in role(kid) != "AXMenuBar" && !windows.contains { CFEqual($0, kid) } }
        while let element = stack.popLast() {
            if role(element) == "AXMenuItem", attribute(element, kAXEnabledAttribute) as? Bool != false, names(element).contains(where: { fits($0, name) }) { return element }
            stack += children(element)
        }
        // A menu that is not a child of the app is in a window.
        if let item = elements(pid).first(where: { role($0) == "AXMenuItem" && attribute($0, kAXEnabledAttribute) as? Bool != false && names($0).contains { fits($0, name) } }) { return item }
        usleep(20_000)
    } while Date() < end
    return nil
}

/// The action of a view that VoiceOver lists by this name, for example Stop of the recording pill.
func perform(_ pid: pid_t, _ name: String) {
    for element in elements(pid) {
        var list: CFArray?
        guard AXUIElementCopyActionNames(element, &list) == .success else { continue }
        if let action = (list as? [String] ?? []).first(where: { $0.hasPrefix("Name:\(name)\n") }) {
            return print("action \(name), status \(AXUIElementPerformAction(element, action as CFString).rawValue)")
        }
    }
    fail("no action \(name)")
}

/// The owner, layer and size of each window on the screen, front first.
func printWindows() {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in list {
        let bounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
        print("\(window[kCGWindowOwnerName as String] ?? "?"), layer \(window[kCGWindowLayer as String] ?? "?"), \(Int(bounds["Width"] ?? 0)) x \(Int(bounds["Height"] ?? 0))")
    }
}

func fnKey(down: Bool) {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 63, keyDown: down) else { fail("no event") }
    event.type = .flagsChanged
    event.flags = down ? .maskSecondaryFn : []
    event.post(tap: .cghidEventTap)
}

/// One key, alone or with modifier keys. The modifier keys are released after it: an event without flags of its own
/// takes the modifier state of the system, so a held Command would turn later typed text into shortcuts.
func key(_ code: CGKeyCode, _ flags: CGEventFlags) {
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { fail("no event") }
        event.flags = flags
        event.post(tap: .cghidEventTap)
        usleep(80_000)
    }
    let modifiers: [(CGEventFlags, CGKeyCode)] = [(.maskCommand, 55), (.maskShift, 56), (.maskAlternate, 58), (.maskControl, 59)]
    for (flag, code) in modifiers where flags.contains(flag) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { fail("no event") }
        event.type = .flagsChanged
        event.flags = []
        event.post(tap: .cghidEventTap)
        usleep(20_000)
    }
}

/// Types the text into the field that has the focus, as a keyboard does.
func type(_ text: String) {
    for character in text {
        var units = Array(String(character).utf16)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { fail("no event") }
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            event.flags = []
            event.post(tap: .cghidEventTap)
            usleep(15_000)
        }
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
func argument(_ index: Int) -> String {
    guard index < arguments.count else { fail("usage: ui text|titles|ping|close <pid> | has|wait|menu|action <pid> <name> [seconds] | press <pid> <name> [seconds] [nth] | typepress <pid> <name> <text> | click <pid> <name> <seconds> [share of the width] | hover|box <pid> <name> <seconds> | over|left|right <pid> <text> [seconds] | area <pid> | window <pid> <x> <y> <width> <height> | drag <pid> <text> <pid of the target> | fn <seconds> | key <code> [command] [shift] | type <text> | windows | trusted | front | screen | pointer <x> <y> | frame <pid> <name> | dragto <pid> <name> <x> <y> | clickchar <pid> <text> <offset> <share> | caret <pid> [text] | reveal <pid> <name> | panel <pid> <name>", 2) }
    return arguments[index]
}
func pid() -> pid_t {
    guard let pid = pid_t(argument(1)) else { fail("no process", 2) }
    return pid
}
func seconds(_ index: Int) -> Double { index < arguments.count ? Double(arguments[index]) ?? 0 : 0 }

switch argument(0) {
case "trusted":
    print(AXIsProcessTrusted() ? "accessibility: yes" : "!! no accessibility")
    print(CGPreflightScreenCaptureAccess() ? "pictures of the screen: yes" : "!! no pictures of the screen")
case "windows":
    printWindows()
case "titles":
    for window in attribute(application(pid()), kAXWindowsAttribute) as? [AXUIElement] ?? [] { print(string(window, kAXTitleAttribute) ?? "(no title)") }
case "text":
    printTexts(pid())
case "ping":
    // How long the main thread of the app needs for one small answer.
    let app = application(pid(), timeout: 2), from = Date()
    var value: AnyObject?
    let status = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
    let took = Int(Date().timeIntervalSince(from) * 1_000)
    print(status == .success ? "answers in \(took) ms" : "NO ANSWER in \(took) ms (status \(status.rawValue))")
case "has", "wait":
    let end = Date().addingTimeInterval(seconds(3))
    while !elements(pid()).contains(where: { names($0).contains { $0.contains(argument(2)) } }) {
        if Date() >= end { exit(1) }
        usleep(250_000)
    }
case "press", "click":
    let clicks = argument(0) == "click"
    let nth = !clicks && arguments.count > 4 ? max(1, Int(argument(4)) ?? 1) : 1
    guard let found = control(pid(), argument(2), forClick: clicks, wait: seconds(3), nth: nth) else { fail("no control \(argument(2))") }
    if clicks { click(found, argument(2), at: arguments.count > 4 ? seconds(4) : 0.5) } else { press(found, argument(2)) }
case "close":
    let window = elements(pid()).first { string($0, kAXSubroleAttribute) == kAXCloseButtonSubrole }
    guard let window else { fail("no window to close") }
    press(window, "the close button")
case "menu":
    // The menu of the icon in the menu bar. The press waits until the menu closes, so it gets a short limit.
    guard let bar = attribute(application(pid()), "AXExtrasMenuBar"), let icon = children(bar as! AXUIElement).first else { fail("no icon in the menu bar") }
    AXUIElementSetMessagingTimeout(icon, 1)
    AXUIElementPerformAction(icon, kAXPressAction as CFString)
    let items = children(icon).flatMap(children)
    guard let item = items.first(where: { names($0).contains(argument(2)) }) else { fail("no menu item \(argument(2)); there are: \(items.compactMap { names($0).first }.joined(separator: " | "))") }
    press(item, argument(2))
case "action":
    perform(pid(), argument(2))
case "over", "left", "right":
    let place = place(of: argument(2), in: pid(), wait: seconds(3))
    point(at: place)
    if argument(0) != "over" {
        let isLeft = argument(0) == "left"
        mouse(isLeft ? .leftMouseDown : .rightMouseDown, place, button: isLeft ? .left : .right)
        mouse(isLeft ? .leftMouseUp : .rightMouseUp, place, button: isLeft ? .left : .right)
    }
    print("\(argument(0)): \(argument(2)) at \(Int(place.x)), \(Int(place.y))")
case "hover", "box":
    // The square of a check box stands on the first text line of its row, and the frame of the box can be larger than the square.
    // The row's button holds the lines of the row: its top is the top of the first line. Half a line of the body font is 8 points.
    let name = argument(2)
    func frames() -> (box: CGRect, row: CGRect) {
        guard let box = control(pid(), name, forClick: true, wait: seconds(3)), role(box) == "AXCheckBox", let boxFrame = frame(box) else { fail("no check box \(name)") }
        guard let row = elements(pid()).first(where: { role($0) == "AXButton" && names($0).contains { fits($0, name) } }), let rowFrame = frame(row) else { fail("no row button \(name)") }
        return (boxFrame, rowFrame)
    }
    func text(_ frame: CGRect) -> String { "\(Int(frame.minX)), \(Int(frame.minY)), \(Int(frame.width)) x \(Int(frame.height))" }
    let before = frames()
    point(at: CGPoint(x: before.box.midX, y: before.row.minY + 8))
    usleep(800_000)
    let during = frames()
    print("the row before the pointer: box \(text(before.box)), row \(text(before.row)); under the pointer: box \(text(during.box)), row \(text(during.row))")
    if before != during { print("!! the row moves under the pointer") }
    if argument(0) == "box" {
        let place = CGPoint(x: during.box.midX, y: during.row.minY + 8)
        printPoint(place)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] { mouse(type, place) }
        print("clicked the box \(name) at \(Int(place.x)), \(Int(place.y))")
    }
case "area":
    guard let area = elements(pid()).first(where: { role($0) == "AXTextArea" }), let frame = frame(area) else { fail("no text area") }
    let place = CGPoint(x: frame.minX + min(60, frame.width / 2), y: frame.minY + min(14, frame.height / 2))
    printPoint(place)
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] { mouse(type, place) }
case "window":
    let window = window(of: pid())
    var corner = CGPoint(x: seconds(2), y: seconds(3)), size = CGSize(width: seconds(4), height: seconds(5))
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &corner)!)
    AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
    print("the window is at \(frame(window).map { "\(Int($0.minX)), \(Int($0.minY)), \(Int($0.width)) x \(Int($0.height))" } ?? "?")")
case "drag":
    let from = place(of: argument(2), in: pid(), wait: 5)
    guard let target = pid_t(argument(3)), let goal = frame(window(of: target)) else { fail("no target") }
    let to = CGPoint(x: goal.midX, y: goal.midY)
    point(at: from)
    mouse(.leftMouseDown, from, pause: 300_000)
    for step in 1 ... 40 {
        let share = Double(step) / 40
        mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share), pause: 25_000)
    }
    usleep(800_000)
    mouse(.leftMouseUp, to, pause: 300_000)
    print("dragged \(argument(2)) from \(Int(from.x)), \(Int(from.y)) to \(Int(to.x)), \(Int(to.y))")
case "key":
    var flags: CGEventFlags = []
    if arguments.contains("command") { flags.insert(.maskCommand) }
    if arguments.contains("shift") { flags.insert(.maskShift) }
    if arguments.contains("option") { flags.insert(.maskAlternate) }
    key(CGKeyCode(argument(1)) ?? 0, flags)
case "type":
    type(argument(1))
case "typepress":
    // Types into the field with the focus, then presses the control at once: a save that the press starts, not the save after
    // the pause. With a menu item, the control is the menu button: a real click opens the menu, and the item is pressed when it
    // shows. KILL_AFTER_MS stops the app that long after the press; KILL_WHEN_FILE and KILL_WHEN_TEXT stop it as soon as the
    // file holds the text. The kill comes from here, so no shell start adds time.
    let inMenu = arguments.count > 4, target = pid(), environment = ProcessInfo.processInfo.environment
    guard let found = control(target, argument(2), forClick: inMenu, wait: 3) else { fail("no control \(argument(2))") }
    type(argument(3))
    let typed = Date()
    func since() -> Int { Int(Date().timeIntervalSince(typed) * 1_000) }
    // The keys and the press come on different paths: the press waits a little for the field to show the last keys.
    let tail = String(argument(3).suffix(8)), shown = Date().addingTimeInterval(0.15)
    while !(attribute(application(target), kAXFocusedUIElementAttribute).map { string($0 as! AXUIElement, kAXValueAttribute)?.contains(tail) == true } ?? false) {
        if Date() >= shown { print("the field with the focus did not show the typed text in 0.15 s"); break }
        usleep(20_000)
    }
    if inMenu {
        click(found, argument(2), at: 0.5)
        guard let item = menuItem(target, argument(4), wait: 3) else { key(53, []); fail("no menu item \(argument(4))") }
        press(item, argument(4))
    } else {
        press(found, argument(2))
    }
    print("the press came \(since()) ms after the last key")
    if let file = environment["KILL_WHEN_FILE"], let text = environment["KILL_WHEN_TEXT"] {
        let end = Date().addingTimeInterval(3)
        while (try? String(contentsOfFile: file, encoding: .utf8))?.contains(text) != true, Date() < end { usleep(10_000) }
        print("the file \((try? String(contentsOfFile: file, encoding: .utf8))?.contains(text) == true ? "holds" : "does not hold") the text \(since()) ms after the last key")
    } else if let wait = environment["KILL_AFTER_MS"].flatMap(Double.init) {
        usleep(useconds_t(wait * 1_000))
    }
    if environment["KILL_WHEN_FILE"] != nil || environment["KILL_AFTER_MS"] != nil {
        kill(target, SIGKILL)
        print("killed \(since()) ms after the last key")
    }
case "typequit":
    // Types into the field with the focus, then ⌘Q, and reports when the app ends. Text on the disk after an end within the save
    // pause (0.75 s) was saved by the quit.
    let target = pid()
    type(argument(2))
    let typed = Date()
    let want = argument(2).trimmingCharacters(in: .whitespaces), shown = typed.addingTimeInterval(0.3)
    var holds = false
    repeat {
        holds = attribute(application(target), kAXFocusedUIElementAttribute).flatMap { string($0 as! AXUIElement, kAXValueAttribute) }?.contains(want) == true
        if holds || Date() >= shown { break }
        usleep(10_000)
    } while true
    print("the editor holds the text: \(holds ? "yes" : "no")")
    key(12, .maskCommand)
    let end = typed.addingTimeInterval(10)
    while kill(target, 0) == 0, Date() < end { usleep(10_000) }
    let took = Int(Date().timeIntervalSince(typed) * 1_000)
    print(kill(target, 0) == 0 ? "still runs \(took) ms after the last key" : "ended \(took) ms after the last key")
case "clickarea":
    // A real click near the top left of the text area whose text holds these words: the first line of a long text.
    guard let area = elements(pid()).first(where: { role($0) == "AXTextArea" && string($0, kAXValueAttribute)?.contains(argument(2)) == true }), let box = frame(area) else { fail("no text area with \(argument(2))") }
    let place = CGPoint(x: box.minX + min(30, box.width / 2), y: box.minY + min(8, box.height / 2))
    point(at: place)
    for type in [CGEventType.leftMouseDown, .leftMouseUp] { mouse(type, place) }
    print("clicked the text area at \(Int(place.x)), \(Int(place.y))")
case "focus":
    let focused = attribute(application(pid()), kAXFocusedUIElementAttribute).map { $0 as! AXUIElement }
    print(focused.map { "focus: \(role($0)) \(names($0).first.map { String($0.prefix(60)) } ?? "")" } ?? "focus: none")
case "front":
    print("front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none")")
case "screen":
    guard let screen = NSScreen.main else { fail("no screen") }
    print("\(Int(screen.frame.width)) \(Int(screen.frame.height))")
case "pointer":
    // The pointer moves to this point of the screen, as a hand moves it away.
    let place = CGPoint(x: seconds(1), y: seconds(2))
    point(at: place)
    print("the pointer is at \(Int(place.x)), \(Int(place.y))")
case "frame":
    let found = elements(pid()).first { names($0).contains { fits($0, argument(2)) } }
    guard let found, let box = frame(found) else { fail("no element \(argument(2))") }
    print("\(Int(box.minX)) \(Int(box.minY)) \(Int(box.width)) \(Int(box.height))")
case "reveal":
    // Turns the mouse wheel over the scroll view of the element with this name until the element is in its visible part.
    func target() -> (CGRect, CGRect)? {
        guard let found = elements(pid()).first(where: { names($0).contains { fits($0, argument(2)) } }), let box = frame(found) else { return nil }
        var parent = attribute(found, kAXParentAttribute).map { $0 as! AXUIElement }
        while let element = parent, role(element) != "AXScrollArea" { parent = attribute(element, kAXParentAttribute).map { $0 as! AXUIElement } }
        guard let scroll = parent, let visible = frame(scroll) else { return nil }
        return (box, visible)
    }
    for _ in 0 ..< 40 {
        guard let (box, visible) = target() else { fail("no element \(argument(2)) in a scroll view") }
        if visible.insetBy(dx: 0, dy: 8).contains(box) { print("\(argument(2)) shows at \(Int(box.midX)), \(Int(box.midY))"); exit(0) }
        point(at: CGPoint(x: visible.midX, y: visible.midY))
        guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: box.midY > visible.maxY ? -3 : 3, wheel2: 0, wheel3: 0) else { fail("no wheel event") }
        wheel.location = CGPoint(x: visible.midX, y: visible.midY)
        wheel.post(tap: .cghidEventTap)
        usleep(150_000)
    }
    fail("\(argument(2)) did not come into view")
case "panel":
    // The elements of the window that holds the element with this name: the frame, the role and the names of each.
    guard let found = elements(pid()).first(where: { names($0).contains { fits($0, argument(2)) } }),
          let window = attribute(found, kAXWindowAttribute).map({ $0 as! AXUIElement }) else { fail("no element \(argument(2)) in a window") }
    var stack = [window]
    while let element = stack.popLast() {
        if let box = frame(element), box.width > 0 {
            print("\(Int(box.minX)) \(Int(box.minY)) \(Int(box.width)) \(Int(box.height)) \(role(element)) \(names(element).joined(separator: " | ").replacingOccurrences(of: "\n", with: " "))")
        }
        stack += children(element).reversed()
    }
case "dragto":
    // A drag with the left button from the element with this name to a point of the screen. The press is 15 pt from the left
    // edge of the element: on the meeting pill that is the red dot, which is no button, also when the pointer opens the pill.
    func box() -> CGRect {
        guard let found = elements(pid()).first(where: { names($0).contains { fits($0, argument(2)) } }), let box = frame(found) else { fail("no element \(argument(2))") }
        return box
    }
    let rest = box()
    point(at: CGPoint(x: rest.minX + 15, y: rest.midY))
    usleep(500_000)
    let open = box(), from = CGPoint(x: open.minX + 15, y: open.midY), to = CGPoint(x: seconds(3), y: seconds(4))
    point(at: from)
    mouse(.leftMouseDown, from, pause: 300_000)
    for step in 1 ... 40 {
        let share = Double(step) / 40
        mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share), pause: 25_000)
    }
    usleep(500_000)
    mouse(.leftMouseUp, to, pause: 300_000)
    print("dragged \(argument(2)) from \(Int(from.x)), \(Int(from.y)) to \(Int(to.x)), \(Int(to.y))")
case "clickchar":
    // A real click on one letter of a text in a text view: the letter at this offset in the text, at this share of its width.
    let text = argument(2), offset = Int(argument(3)) ?? 0, share = seconds(4)
    guard let area = elements(pid()).first(where: { role($0) == "AXTextArea" && string($0, kAXValueAttribute)?.contains(text) == true }),
          let value = string(area, kAXValueAttribute), let words = value.range(of: text) else { fail("no text area with \(text)") }
    var letter = CFRange(location: NSRange(words, in: value).location + offset, length: 1), bounds: AnyObject?, rect = CGRect.zero
    guard let argument = AXValueCreate(.cfRange, &letter),
          AXUIElementCopyParameterizedAttributeValue(area, kAXBoundsForRangeParameterizedAttribute as CFString, argument, &bounds) == .success,
          let bounds, AXValueGetValue(bounds as! AXValue, .cgRect, &rect), rect.width > 0 else { fail("no place of letter \(offset) of \(text)") }
    let place = CGPoint(x: rect.minX + rect.width * share, y: rect.midY)
    // A letter under the edge of its scroll view takes no click.
    var parent = attribute(area, kAXParentAttribute).map { $0 as! AXUIElement }
    while let element = parent, role(element) != "AXScrollArea" { parent = attribute(element, kAXParentAttribute).map { $0 as! AXUIElement } }
    if let scroll = parent, let visible = frame(scroll), !visible.contains(place) { fail("letter \(offset) of \(text) is outside the visible part, at \(Int(place.x)), \(Int(place.y))") }
    point(at: place)
    for type in [CGEventType.leftMouseDown, .leftMouseUp] { mouse(type, place) }
    print("clicked letter \(offset) of \(text) at \(String(format: "%.1f", place.x)), \(Int(place.y)) (letter \(String(format: "%.1f", rect.minX)) to \(String(format: "%.1f", rect.maxX)))")
case "caret":
    // The selection of the focused text view, and where a text starts and ends in it.
    let focused = attribute(application(pid()), kAXFocusedUIElementAttribute).map { $0 as! AXUIElement }
    guard let focused, let value = string(focused, kAXValueAttribute), let selected = attribute(focused, kAXSelectedTextRangeAttribute) else { fail("caret: no focused text") }
    var range = CFRange()
    AXValueGetValue(selected as! AXValue, .cfRange, &range)
    let text = value as NSString
    let before = text.substring(with: NSRange(location: max(0, range.location - 12), length: min(12, range.location)))
    let after = text.substring(with: NSRange(location: min(range.location, text.length), length: min(12, max(0, text.length - range.location))))
    print("caret: \(range.location) length \(range.length), before “\(before)” after “\(after)”")
    if arguments.count > 2 {
        let found = text.range(of: argument(2))
        print(found.location == NSNotFound ? "the text is not there" : "the text starts at \(found.location) and ends at \(NSMaxRange(found))")
    }
case "fn":
    fnKey(down: true)
    usleep(UInt32(seconds(1) * 1_000_000))
    fnKey(down: false)
    // An event of a process that has ended can get lost.
    usleep(500_000)
default:
    fail("no such command", 2)
}
