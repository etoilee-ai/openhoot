// Accessibility driver for one OpenHoot process, addressed by PID so it never touches another OpenHoot.
// It presses elements through AXPress and reads windows through CGWindowList: no pointer moves,
// no synthesized keys, no activation. Built and invoked by openhoot-verify.sh.
import AppKit
import ApplicationServices
import CoreGraphics

let usage = """
    usage: openhoot-ax trust
           openhoot-ax front
           openhoot-ax tree <pid> [max-depth]
           openhoot-ax find <pid> <role> <name>
           openhoot-ax wait <pid> <role> <name> [seconds]
           openhoot-ax press <pid> <role> <name>
           openhoot-ax menu <pid> [item]
           openhoot-ax windows <pid>
    <name> matches AXTitle, AXDescription, AXValue, AXIdentifier or AXSubrole exactly.
    """

func fail(_ message: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(code)
}

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func string(_ element: AXUIElement, _ name: String) -> String? {
    attribute(element, name) as? String
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func frame(_ element: AXUIElement) -> String? {
    guard let position = attribute(element, kAXPositionAttribute),
        let size = attribute(element, kAXSizeAttribute)
    else { return nil }
    var point = CGPoint.zero
    var extent = CGSize.zero
    AXValueGetValue(position as! AXValue, .cgPoint, &point)
    AXValueGetValue(size as! AXValue, .cgSize, &extent)
    return "\(Int(point.x)),\(Int(point.y)),\(Int(extent.width))x\(Int(extent.height))"
}

/// Window buttons carry no title, so their subrole (AXCloseButton, AXMinimizeButton) also names them.
func names(_ element: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXIdentifierAttribute, kAXSubroleAttribute]
        .compactMap { string(element, $0) }.filter { !$0.isEmpty }
}

func line(_ element: AXUIElement) -> String {
    var parts = [string(element, kAXRoleAttribute) ?? "?"]
    if let subrole = string(element, kAXSubroleAttribute) { parts[0] += "/" + subrole }
    for (label, key) in [
        ("title", kAXTitleAttribute), ("desc", kAXDescriptionAttribute), ("value", kAXValueAttribute),
        ("id", kAXIdentifierAttribute),
    ] {
        if let text = string(element, key), !text.isEmpty {
            parts.append("\(label)=\"\(text.replacingOccurrences(of: "\n", with: "\\n"))\"")
        }
    }
    if let enabled = attribute(element, kAXEnabledAttribute) as? Bool, !enabled { parts.append("disabled") }
    if let frame = frame(element) { parts.append("frame=\(frame)") }
    return parts.joined(separator: " ")
}

func application(_ argument: String) -> AXUIElement {
    guard let pid = pid_t(argument), NSRunningApplication(processIdentifier: pid) != nil else {
        fail("No running application with PID \(argument)")
    }
    guard AXIsProcessTrusted() else {
        fail(
            "Accessibility is not granted to the app that runs this shell (System Settings > Privacy & Security > Accessibility).",
            3)
    }
    let element = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(element, 3)
    return element
}

/// Windows and the status item; the app's main menu bar is AppKit boilerplate and is skipped.
func roots(_ app: AXUIElement) -> [AXUIElement] {
    var result = (attribute(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    if let extras = attribute(app, "AXExtrasMenuBar") { result.append(extras as! AXUIElement) }
    return result
}

func walk(_ element: AXUIElement, depth: Int, limit: Int, visit: (AXUIElement, Int) -> Bool) -> Bool {
    if visit(element, depth) { return true }
    guard depth < limit else { return false }
    for child in children(element) where walk(child, depth: depth + 1, limit: limit, visit: visit) {
        return true
    }
    return false
}

func find(_ app: AXUIElement, role: String, name: String) -> AXUIElement? {
    var found: AXUIElement?
    for root in roots(app) {
        let hit = walk(root, depth: 0, limit: 40) { element, _ in
            guard string(element, kAXRoleAttribute) == role, names(element).contains(name) else { return false }
            found = element
            return true
        }
        if hit { return found }
    }
    return nil
}

func statusMenu(_ app: AXUIElement) -> (item: AXUIElement, menu: AXUIElement?) {
    guard let extras = attribute(app, "AXExtrasMenuBar"), let item = children(extras as! AXUIElement).first else {
        fail("The process has no status item")
    }
    let menu = children(item).first { string($0, kAXRoleAttribute) == kAXMenuRole }
    return (item, menu)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { fail(usage, 2) }

switch command {
case "trust":
    print("accessibility=\(AXIsProcessTrusted()) screen_recording=\(CGPreflightScreenCaptureAccess())")
case "front":
    guard let front = NSWorkspace.shared.frontmostApplication else { fail("No frontmost application") }
    print("pid=\(front.processIdentifier) bundle=\(front.bundleIdentifier ?? "-") name=\(front.localizedName ?? "-")")
case "tree" where arguments.count >= 2:
    let app = application(arguments[1])
    let limit = arguments.count > 2 ? Int(arguments[2]) ?? 12 : 12
    print(line(app))
    for root in roots(app) {
        _ = walk(root, depth: 1, limit: limit) { element, depth in
            print(String(repeating: "  ", count: depth) + line(element))
            return false
        }
    }
case "find" where arguments.count == 4:
    let app = application(arguments[1])
    guard let element = find(app, role: arguments[2], name: arguments[3]) else {
        fail("Not found: \(arguments[2]) \"\(arguments[3])\"")
    }
    print(line(element))
case "wait" where arguments.count >= 4:
    let app = application(arguments[1])
    let seconds = arguments.count > 4 ? Double(arguments[4]) ?? 30 : 30
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if let element = find(app, role: arguments[2], name: arguments[3]) {
            print(line(element))
            exit(0)
        }
        Thread.sleep(forTimeInterval: 0.25)
    }
    fail("Timed out after \(Int(seconds)) s waiting for \(arguments[2]) \"\(arguments[3])\"")
case "press" where arguments.count == 4:
    let app = application(arguments[1])
    guard let element = find(app, role: arguments[2], name: arguments[3]) else {
        fail("Not found: \(arguments[2]) \"\(arguments[3])\"")
    }
    let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
    if result == .cannotComplete {
        print("unconfirmed press " + line(element))
        fail("AXPress sent but the App did not confirm it; wait for the expected state before trusting it", 3)
    }
    guard result == .success else { fail("AXPress failed: \(result.rawValue)") }
    print("pressed " + line(element))
case "menu" where arguments.count >= 2:
    let app = application(arguments[1])
    let opened = statusMenu(app)
    // Opening a status menu enters AppKit's menu tracking; the AXPress reply can time out while the
    // menu stays open, so poll for its items instead of trusting the result code.
    AXUIElementSetMessagingTimeout(opened.item, 1)
    _ = AXUIElementPerformAction(opened.item, kAXPressAction as CFString)
    var menu: AXUIElement?
    let deadline = Date().addingTimeInterval(5)
    while menu == nil, Date() < deadline {
        menu = statusMenu(app).menu.flatMap { children($0).isEmpty ? nil : $0 }
        if menu == nil { Thread.sleep(forTimeInterval: 0.1) }
    }
    guard let menu else { fail("The status menu did not open") }
    let items = children(menu).filter { string($0, kAXRoleAttribute) == kAXMenuItemRole }
    for item in items { print(line(item)) }
    guard arguments.count > 2 else {
        _ = AXUIElementPerformAction(menu, kAXCancelAction as CFString)
        exit(0)
    }
    guard let target = items.first(where: { names($0).contains(arguments[2]) }) else {
        _ = AXUIElementPerformAction(menu, kAXCancelAction as CFString)
        fail("No status menu item \"\(arguments[2])\"")
    }
    AXUIElementSetMessagingTimeout(target, 2)
    let result = AXUIElementPerformAction(target, kAXPressAction as CFString)
    // A menu item that quits the App can tear down its AX connection before replying.
    guard [.success, .cannotComplete, .invalidUIElement].contains(result) else {
        fail("AXPress on \"\(arguments[2])\" failed: \(result.rawValue)")
    }
    print("pressed menu item \"\(arguments[2])\"")
case "windows" where arguments.count == 2:
    guard let pid = Int(arguments[1]) else { fail(usage, 2) }
    var count: UInt32 = 0
    var displayIDs = [CGDirectDisplayID](repeating: 0, count: 16)
    CGGetActiveDisplayList(UInt32(displayIDs.count), &displayIDs, &count)
    // Window bounds and display bounds share the global top-left coordinate space.
    let displays = displayIDs.prefix(Int(count)).map(CGDisplayBounds)
    let list = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
    for window in list where (window[kCGWindowOwnerPID as String] as? Int) == pid {
        let bounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
        let id = window[kCGWindowNumber as String] as? Int ?? 0
        let layer = window[kCGWindowLayer as String] as? Int ?? 0
        let onscreen = window[kCGWindowIsOnscreen as String] as? Bool ?? false
        let name = window[kCGWindowName as String] as? String ?? ""
        let frame = CGRect(
            x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
        let ondisplay = displays.contains { $0.intersects(frame) }
        let size = "\(Int(frame.width))x\(Int(frame.height))"
        let origin = "\(Int(frame.minX)),\(Int(frame.minY))"
        print(
            "id=\(id) layer=\(layer) onscreen=\(onscreen) ondisplay=\(ondisplay) frame=\(origin),\(size) name=\"\(name)\""
        )
    }
default:
    fail(usage, 2)
}
