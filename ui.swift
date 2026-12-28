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

/// The first enabled control with this name. A click also goes to a text field, and to a dimmed one, as a user can click it.
func control(_ pid: pid_t, _ name: String, forClick: Bool, wait seconds: Double) -> AXUIElement? {
    let end = Date().addingTimeInterval(seconds)
    repeat {
        let found = elements(pid).first {
            let isField = forClick && role($0) == "AXTextField"
            guard isField || pressable.contains(role($0)) && attribute($0, kAXEnabledAttribute) as? Bool != false else { return false }
            return names($0).contains { fits($0, name) }
        }
        if found != nil || Date() >= end { return found }
        usleep(250_000)
    } while true
}

func printTexts(_ pid: pid_t) {
    for element in elements(pid) {
        let role = role(element), label = names(element).first
        switch role {
        case "AXStaticText", "AXHeading":
            if let text = string(element, kAXValueAttribute) ?? label { print(text) }
        case "AXTextField", "AXTextArea", "AXSearchField":
            print("[field \(string(element, kAXPlaceholderValueAttribute) ?? label ?? "")] \(string(element, kAXValueAttribute) ?? "")")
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
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: place, mouseButton: button)?.post(tap: .cghidEventTap)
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

/// One key, alone or with modifier keys.
func key(_ code: CGKeyCode, _ flags: CGEventFlags) {
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { fail("no event") }
        event.flags = flags
        event.post(tap: .cghidEventTap)
        usleep(80_000)
    }
}

/// Types the text into the field that has the focus, as a keyboard does.
func type(_ text: String) {
    for character in text {
        var units = Array(String(character).utf16)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { fail("no event") }
            // Else it keeps the modifier keys of the shortcut before it.
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            event.post(tap: .cghidEventTap)
            usleep(15_000)
        }
    }
}

/// The transcript: the text area whose lines start with a time and a tab.
func transcript(_ pid: pid_t) -> AXUIElement? {
    elements(pid).filter { role($0) == "AXTextArea" }.max { timedLines(of: $0).count < timedLines(of: $1).count }
}

/// Each line that starts with a time, with the range of the line and of its time in the text.
func timedLines(of area: AXUIElement) -> [(range: NSRange, timeRange: NSRange, time: String)] {
    let text = (string(area, kAXValueAttribute) ?? "") as NSString
    var lines: [(range: NSRange, timeRange: NSRange, time: String)] = []
    var location = 0
    while location < text.length {
        let line = text.paragraphRange(for: NSRange(location: location, length: 0))
        let tab = text.range(of: "\t", range: line)
        if tab.location != NSNotFound {
            let timeRange = NSRange(location: line.location, length: tab.location - line.location)
            let time = text.substring(with: timeRange)
            if time.range(of: #"^\d{1,2}(:\d{2}){1,2}$"#, options: .regularExpression) != nil { lines.append((line, timeRange, time)) }
        }
        location = NSMaxRange(line)
    }
    return lines
}

/// The character under a point of the screen, from the text area itself.
func characterIndex(in area: AXUIElement, at point: CGPoint) -> Int? {
    var place = point, value: AnyObject?, range = CFRange()
    guard let position = AXValueCreate(.cgPoint, &place),
          AXUIElementCopyParameterizedAttributeValue(area, kAXRangeForPositionParameterizedAttribute as CFString, position, &value) == .success,
          AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
    return range.location
}

/// The part of the text area that the scroll view shows.
func shownFrame(of area: AXUIElement) -> CGRect? {
    var parent: AnyObject?
    AXUIElementCopyAttributeValue(area, kAXParentAttribute as CFString, &parent)
    guard let scroll = parent, role(scroll as! AXUIElement) == "AXScrollArea" else { return frame(area) }
    return frame(scroll as! AXUIElement)
}


func wheel(_ lines: Int32, at place: CGPoint) {
    mouse(.mouseMoved, place)
    for _ in 0 ..< 10 {
        CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines / 10, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
        usleep(30_000)
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
func argument(_ index: Int) -> String {
    guard index < arguments.count else { fail("usage: ui text|titles|ping|close <pid> | has|wait|press|menu|action <pid> <name> [seconds] | click <pid> <name> <seconds> [share of the width] | over|left|right|accessory <pid> <text> [seconds] | area <pid> | window <pid> <x> <y> <width> <height> | drag <pid> <text> <pid of the target> | fn <seconds> | key <code> [command] [shift] | type <text> | windows | trusted", 2) }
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
    guard let found = control(pid(), argument(2), forClick: clicks, wait: seconds(3)) else { fail("no control \(argument(2))") }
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
    print(String(format: "pressed at %.3f", Date().timeIntervalSince1970))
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
case "accessory":
    // The text view draws this button at the right end of the line under the pointer. It is no element of its own.
    let line = place(of: argument(2), in: pid(), wait: seconds(3))
    guard let area = elements(pid()).first(where: { role($0) == "AXTextArea" }), let edge = frame(area)?.maxX else { fail("no text area") }
    let button = CGPoint(x: edge - 90, y: line.y)
    point(at: line)
    for x in stride(from: line.x, to: button.x, by: 20) { mouse(.mouseMoved, CGPoint(x: x, y: line.y), pause: 10_000) }
    mouse(.mouseMoved, button, pause: 300_000)
    for type in [CGEventType.leftMouseDown, .leftMouseUp] { mouse(type, button) }
    print("clicked the button of the line at \(Int(button.x)), \(Int(button.y))")
case "card":
    // The answer of an Ask: its text must stand between the close button of the card and Copy.
    let all = elements(pid())
    guard let index = all.lastIndex(where: { role($0) == "AXButton" && names($0).contains { $0.hasPrefix("Cop") } && !names($0).contains { $0.contains("doc.on.doc") } }),
          let text = all[..<index].last(where: { role($0) == "AXTextArea" }).flatMap(frame),
          let close = all[..<index].last(where: { names($0).contains("xmark") }).flatMap(frame),
          let copy = frame(all[index]) else { print("no answer card"); break }
    let right = text.minY >= close.minY && text.maxY <= copy.minY + 1
    print("\(right ? "right" : "!! WRONG"): the text is \(Int(text.height)) high, starts \(Int(text.minY - close.maxY)) below the close button and ends \(Int(copy.minY - text.maxY)) above Copy")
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
    key(CGKeyCode(argument(1)) ?? 0, flags)
case "type":
    type(argument(1))
case "fn":
    fnKey(down: true)
    usleep(UInt32(seconds(1) * 1_000_000))
    fnKey(down: false)
    // An event of a process that has ended can get lost.
    usleep(500_000)
case "links":
    // Each timed line of the transcript is a link, in order, and each link that shows stands on the time of its own line.
    guard let area = transcript(pid()) else { fail("no transcript") }
    let lines = timedLines(of: area), links = children(area).filter { role($0) == "AXLink" }
    let shown = shownFrame(of: area) ?? .zero
    var checked: [Int] = [], wrong: [String] = []
    for (index, link) in links.enumerated() {
        guard let box = frame(link), shown.contains(CGPoint(x: box.midX, y: box.midY)) else { continue }
        let at = characterIndex(in: area, at: CGPoint(x: box.midX, y: box.midY))
        let found = at.flatMap { at in lines.firstIndex { NSLocationInRange(at, $0.timeRange) } }
        checked.append(index)
        if found != index {
            let shown = found.map { "the time of line \($0) (\(lines[$0].time))" } ?? "no time"
            wrong.append("link \(index) at \(Int(box.midX)), \(Int(box.midY)) stands on \(shown), its own is \(index < lines.count ? lines[index].time : "missing")")
        }
    }
    print("links \(links.count), timed lines \(lines.count), links in sight \(checked.first.map { "\($0)" } ?? "-")...\(checked.last.map { "\($0)" } ?? "-") (\(checked.count)), wrong \(wrong.count)")
    wrong.prefix(5).forEach { print("!! \($0)") }
    if links.count != lines.count || checked.isEmpty || !wrong.isEmpty { exit(1) }
case "scrolled":
    // How far the end of the text is below the part in sight (the app follows at 8 pt or less), the character at the top left,
    // the first character in sight, how far the start of the text is above the part in sight, the characters at
    // 8, 14, 20 and 26 pt below the upper edge, and the lines.
    guard let area = transcript(pid()), let whole = frame(area), let shown = shownFrame(of: area) else { fail("no transcript") }
    let top = characterIndex(in: area, at: CGPoint(x: shown.minX + 12, y: shown.minY + 8)) ?? -1
    var visible: AnyObject?, range = CFRange(location: -1, length: 0)
    if AXUIElementCopyAttributeValue(area, kAXVisibleCharacterRangeAttribute as CFString, &visible) == .success, let visible {
        AXValueGetValue(visible as! AXValue, .cfRange, &range)
    }
    let hits = [8, 14, 20, 26].map { characterIndex(in: area, at: CGPoint(x: shown.minX + 12, y: shown.minY + CGFloat($0))).map(String.init) ?? "-" }
    print("below \(Int((whole.maxY - shown.maxY).rounded())) top \(top) first \(range.location) above \(Int((shown.minY - whole.minY).rounded())) hits \(hits.joined(separator: ",")) lines \(timedLines(of: area).count)")
case "wheel":
    // Lines to scroll: above 0 moves the text down, to its start.
    guard let area = transcript(pid()), let box = shownFrame(of: area) else { fail("no transcript") }
    wheel(Int32(argument(2)) ?? 0, at: CGPoint(x: box.midX, y: box.midY))
    print("wheel \(argument(2))")
case "select":
    guard let area = transcript(pid()) else { fail("no transcript") }
    var range = CFRange(location: Int(argument(2)) ?? 0, length: Int(argument(3)) ?? 0)
    AXUIElementSetAttributeValue(area, kAXSelectedTextRangeAttribute as CFString, AXValueCreate(.cfRange, &range)!)
    fallthrough
case "selection":
    guard let area = transcript(pid()) else { fail("no transcript") }
    var range = CFRange()
    if let value = attribute(area, kAXSelectedTextRangeAttribute) { AXValueGetValue(value as! AXValue, .cfRange, &range) }
    print("selection \(range.location) \(range.length): \(string(area, kAXSelectedTextAttribute) ?? "")")
case "focus":
    var focused: AnyObject?
    AXUIElementCopyAttributeValue(application(pid()), kAXFocusedUIElementAttribute as CFString, &focused)
    guard let element = focused else { fail("nothing has the focus") }
    let value = (string(element as! AXUIElement, kAXValueAttribute) ?? "").prefix(40).replacingOccurrences(of: "\n", with: " ")
    print("focus \(role(element as! AXUIElement)) \(string(element as! AXUIElement, kAXDescriptionAttribute) ?? ""): \(value)")
case "line":
    // A real click in the text of the timed line with this number (0 is the first, -1 the last), or on its time.
    guard let area = transcript(pid()) else { fail("no transcript") }
    let lines = timedLines(of: area), links = children(area).filter { role($0) == "AXLink" }
    let number = (Int(argument(2)) ?? 0) < 0 ? lines.count + (Int(argument(2)) ?? 0) : Int(argument(2)) ?? 0
    guard number >= 0, number < lines.count, number < links.count, let box = frame(links[number]) else { fail("no line \(argument(2)) with a link") }
    let onTime = arguments.count > 3 && argument(3) == "time"
    let place = onTime ? CGPoint(x: box.midX, y: box.midY) : CGPoint(x: box.maxX + 230, y: box.midY)
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] { mouse(type, place) }
    print("clicked \(onTime ? "the time" : "the text") of line \(number) (\(lines[number].time)) at \(Int(place.x)), \(Int(place.y))")
default:
    fail("no such command", 2)
}
