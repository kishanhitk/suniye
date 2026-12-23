import ApplicationServices
import Foundation

// Sets the text of the list's search field, one text after the other, and measures how long the app's main thread gives no answer.
// Usage: block <pid> <limit in seconds for each text> <text>...
let pid = pid_t(CommandLine.arguments[1])!, limit = Double(CommandLine.arguments[2])!
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, Float(limit))
func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var found: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success ? found : nil
}
/// The same way through the elements as the driver: windows and children, no menu bar, no app inside the app.
func field() -> (AXUIElement?, String) {
    var stack = (value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []) + (value(app, kAXChildrenAttribute) as? [AXUIElement] ?? [])
    // The list of windows leaves out a window on another Space.
    for name in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
        if let window = value(app, name) { stack.append(window as! AXUIElement) }
    }
    var seen = 0, fields: [String] = []
    while let element = stack.popLast(), seen < 20_000 {
        seen += 1
        let role = value(element, kAXRoleAttribute) as? String ?? "?"
        if role == "AXMenuBar" || role == "AXApplication" { continue }
        if role == "AXTextField" {
            let texts = [kAXPlaceholderValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute].compactMap { value(element, $0) as? String }
            if texts.contains(where: { $0.hasPrefix("Search meetings") }) { return (element, "") }
            fields.append(texts.joined(separator: "/"))
        }
        stack += value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    return (nil, "\(seen) elements, text fields: \(fields)")
}
var found = field()
for _ in 0 ..< 20 where found.0 == nil { usleep(500_000); found = field() }
guard let search = found.0 else { print("no search field: \(found.1)"); exit(1) }
AXUIElementSetMessagingTimeout(search, Float(limit))
_ = AXUIElementSetAttributeValue(search, kAXFocusedAttribute as CFString, kCFBooleanTrue)
func cpu() -> Double {
    var info = proc_taskinfo()
    guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size)) > 0 else { return 0 }
    var base = mach_timebase_info_data_t(); mach_timebase_info(&base)
    return Double(info.pti_total_user + info.pti_total_system) * Double(base.numer) / Double(base.denom) / 1e9
}
for text in CommandLine.arguments.dropFirst(3) {
    let used = cpu(), started = ContinuousClock.now
    let set = AXUIElementSetAttributeValue(search, kAXValueAttribute as CFString, text as CFString)
    // Asks for the value again and again until the app has answered each request fast for one second.
    var longest = 0.0, blocked = 0.0, last = ContinuousClock.now, quiet = ContinuousClock.now
    let seconds = { (a: ContinuousClock.Instant, b: ContinuousClock.Instant) in Double((b - a).components.seconds) + Double((b - a).components.attoseconds) / 1e18 }
    let first = seconds(started, last)
    longest = first; blocked = first > 0.05 ? first : 0
    while seconds(quiet, .now) < 1, seconds(started, .now) < limit {
        last = .now
        _ = value(search, kAXValueAttribute)
        let took = seconds(last, .now)
        if took > 0.05 { blocked += took; quiet = .now }
        longest = max(longest, took)
        usleep(5_000)
    }
    print(String(format: "%-10@ %@ blocked %.2f s in total, longest %.2f s, CPU %.1f s%@", "\"\(text)\"" as NSString, set == .success ? "set," : "NOT SET (\(set.rawValue)),", blocked, longest, cpu() - used, seconds(started, .now) >= limit ? ", stopped at the limit" : ""))
}
