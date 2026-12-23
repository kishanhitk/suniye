import ApplicationServices
import Foundation

// The longest time that the main thread of an app takes to answer: answer <pid> <questions> <pause in ms>. Prints milliseconds.
let app = AXUIElementCreateApplication(pid_t(CommandLine.arguments[1])!)
AXUIElementSetMessagingTimeout(app, 30)
var longest = 0.0
for _ in 0 ..< Int(CommandLine.arguments[2])! {
    let started = Date()
    var value: CFTypeRef?
    _ = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value)
    longest = max(longest, Date().timeIntervalSince(started) * 1_000)
    usleep(UInt32(CommandLine.arguments[3])! * 1_000)
}
print(Int(longest.rounded(.up)))
