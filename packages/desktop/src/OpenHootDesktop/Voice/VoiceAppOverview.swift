import AppKit
import ApplicationServices
import Carbon.HIToolbox
import OpenHootConnectorContracts
import OpenHootContracts
import ScreenCaptureKit

/// Read-only fallback. An app observation has no input binding, even when it contains just one window.
enum VoiceAppOverview {
    struct Surface: Equatable, Sendable {
        let pid: pid_t
        let id: CGWindowID
        let frame: CGRect
        let layer: Int
    }

    struct Window {
        enum Kind { case standard, dialog, other }
        let frame: CGRect
        let kind: Kind
        let focused: Bool
        let main: Bool
    }

    /// CG supplies z-order. AX supplies roles and identity. A unique frame must join the two
    /// in both directions. Never choose a sibling by its title, size or number of controls.
    static func select(pid: pid_t, rows: [Surface], windows: [Window]) -> [Surface] {
        let stack = rows.filter { $0.pid == pid }
        guard pid > 0, let front = stack.first,
            windows.filter(\.focused).count <= 1, windows.filter(\.main).count <= 1,
            Set(stack.map(\.id)).count == stack.count
        else { return [] }
        func match(_ surface: Surface) -> Window? {
            let hits = windows.filter { $0.frame == surface.frame }
            guard surface.id != kCGNullWindowID, !surface.frame.isEmpty, !surface.frame.isInfinite,
                hits.count == 1, stack.filter({ $0.frame == surface.frame }).count == 1
            else { return nil }
            return hits[0]
        }
        guard let top = match(front) else { return [] }
        let dialog = top.kind == .dialog
        if dialog {
            guard (0...Int(CGWindowLevelForKey(.modalPanelWindow))).contains(front.layer) else { return [] }
        } else if top.kind != .standard {
            return []
        }
        let primary = windows.filter { $0.kind == .standard }
        let anchor = stack.dropFirst(dialog ? 1 : 0).first
        if let anchor, anchor.layer == 0, let main = match(anchor), main.kind == .standard,
            primary.count == 1, main.main || main.focused || (dialog && top.focused && windows.count == 2),
            main.focused || (dialog && top.focused) || !windows.contains(where: \.focused)
        {
            if dialog && front.frame.intersects(anchor.frame) { return [anchor, front] }
            return [anchor]
        }
        // A foreground dialog can stand alone. Never substitute the main window of another document.
        return dialog && (top.focused || !windows.contains(where: \.focused)) ? [front] : []
    }

    private struct Snapshot: Equatable, Sendable {
        let sources: [Surface]
        let identities: [VoiceKeyboardElement]
        let focus: VoiceKeyboardElement?
        let recipient: VoiceKeyboardElement?
    }

    private static func snapshot(_ reader: AppElements, pid: pid_t) -> Snapshot? {
        // An unsupported optional attribute is different from an unresponsive AX process.
        func read(_ element: AXUIElement, _ names: [String]) -> [AnyObject]? {
            guard !Task.isCancelled, reader.owner(of: element) == pid,
                let fields = reader.values(element, names, timeout: 0.06)
            else { return nil }
            for field in fields where CFGetTypeID(field) == AXValueGetTypeID() {
                let value = field as! AXValue
                if AXValueGetType(value) != .axError { continue }
                var error = AXError.success
                guard AXValueGetValue(value, .axError, &error),
                    error == .noValue || error == .attributeUnsupported || error == .notImplemented
                else { return nil }
            }
            return fields
        }
        let app = AXUIElementCreateApplication(pid)
        guard
            let fields = read(
                app,
                [
                    kAXFrontmostAttribute, kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute,
                    kAXMainWindowAttribute, kAXWindowsAttribute,
                ]), fields[0] as? Bool == true, let items = fields[4] as? [AnyObject], (1...24).contains(items.count)
        else { return nil }
        let focused = AppElements.element(fields[1])
        let recipient = AppElements.element(fields[2])
        let main = AppElements.element(fields[3])
        var recipientWindow: AXUIElement?
        if let recipient {
            guard let flags = read(recipient, [kAXRoleAttribute, kAXWindowAttribute]),
                flags[0] as? String != kAXSecureTextFieldSubrole,
                TextInsertion.inspect(recipient).privacy == .standard
            else { return nil }
            recipientWindow = AppElements.element(flags[1])
        } else {
            // A custom-drawn app may have a key window with no focused control.
            // Failed IPC or a malformed reply cannot establish absence of a field.
            guard CFGetTypeID(fields[2]) == AXValueGetTypeID() else { return nil }
            let missing = fields[2] as! AXValue
            var status = AXError.success
            guard AXValueGetType(missing) == .axError, AXValueGetValue(missing, .axError, &status),
                status == .noValue || status == .attributeUnsupported
            else { return nil }
        }
        var windows: [Window] = []
        var keys: [VoiceKeyboardElement] = []
        for item in items {
            guard let window = AppElements.element(item),
                let attributes = read(
                    window,
                    [
                        kAXPositionAttribute, kAXSizeAttribute, kAXRoleAttribute, kAXSubroleAttribute,
                        kAXModalAttribute, kAXMinimizedAttribute, kAXDocumentAttribute,
                    ])
            else { return nil }
            if attributes[5] as? Bool == true { continue }
            guard let frame = AppElements.frame(position: attributes[0], size: attributes[1]) else { return nil }
            let role = attributes[2] as? String
            let subrole = attributes[3] as? String
            var kind = Window.Kind.other
            if (attributes[6] as? String)?.isEmpty != false, attributes[6] as? URL == nil {
                let dialog = subrole == "AXDialog" || attributes[4] as? Bool == true
                if role == "AXDialog" || (role == kAXWindowRole && dialog) {
                    kind = .dialog
                } else if role == kAXWindowRole && (subrole?.isEmpty != false || subrole == kAXStandardWindowSubrole) {
                    kind = .standard
                }
            }
            windows.append(
                Window(
                    frame: frame, kind: kind, focused: focused.map { CFEqual($0, window) } ?? false,
                    main: main.map { CFEqual($0, window) } ?? false))
            keys.append(VoiceKeyboardElement(object: window))
        }
        guard focused == nil || windows.contains(where: \.focused),
            main == nil || windows.contains(where: \.main),
            let rows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        var stack: [Surface] = []
        for row in rows where row[kCGWindowOwnerPID as String] as? pid_t == pid {
            if row[kCGWindowAlpha as String] as? Double == 0 || row[kCGWindowIsOnscreen as String] as? Bool == false {
                continue
            }
            guard let id = row[kCGWindowNumber as String] as? CGWindowID,
                let layer = row[kCGWindowLayer as String] as? Int,
                let raw = row[kCGWindowBounds as String] as? [String: Any],
                let frame = CGRect(dictionaryRepresentation: raw as CFDictionary)
            else { return nil }
            if !frame.isEmpty { stack.append(.init(pid: pid, id: id, frame: frame, layer: layer)) }
        }
        let selected = select(pid: pid, rows: stack, windows: windows)
        guard !selected.isEmpty else { return nil }
        let identities = selected.compactMap { source in
            windows.firstIndex(where: { $0.frame == source.frame }).map { keys[$0] }
        }
        if let recipientWindow, !identities.contains(where: { CFEqual($0.object, recipientWindow) }),
            focused.map({ CFEqual($0, recipientWindow) }) != true
        {
            return nil
        }
        return Snapshot(
            sources: selected, identities: identities, focus: focused.map { .init(object: $0) },
            recipient: recipient.map { .init(object: $0) })
    }

    @MainActor static func capture(pid: pid_t) async -> LocalToolPicture? {
        // Chrome keeps its own document and tab checks. Do not use this fallback there.
        func allowed() -> Bool {
            guard !Task.isCancelled, pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
                RunningApps.isFrontmost(pid), let app = NSRunningApplication(processIdentifier: pid),
                app.isActive, app.activationPolicy == .regular, let bundle = app.bundleIdentifier,
                !bundle.hasPrefix("com.google.Chrome")
            else { return false }
            return WindowPictures.allowed && AXIsProcessTrusted() && !IsSecureEventInputEnabled()
        }
        let reader = AppElements()
        func current() async -> Snapshot? {
            guard allowed(), let sample = try? await reader.run({ snapshot($0, pid: pid) }), allowed() else {
                return nil
            }
            return sample
        }
        guard let initial = await current(),
            let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        else { return nil }
        var windows: [SCWindow] = []
        var area = CGRect.null
        for source in initial.sources {
            let matches = content.windows.filter { $0.windowID == source.id }
            guard matches.count == 1, let window = matches.first,
                window.owningApplication?.processID == pid, window.isOnScreen,
                window.frame == source.frame, Int(window.windowLayer) == source.layer
            else { return nil }
            windows.append(window)
            area = area.union(source.frame)
        }
        guard let display = content.displays.first(where: { $0.frame.contains(area) }),
            await current() == initial
        else { return nil }
        let filter = SCContentFilter(display: display, including: windows)
        filter.includeMenuBar = false
        let options = SCStreamConfiguration()
        options.includeChildWindows = false
        options.ignoreShadowsDisplay = true
        options.showsCursor = false
        options.sourceRect = WindowPictures.Capture.sourceRect(window: area, on: display.frame)
        let size = WindowPictures.fitted(width: Int(area.width), height: Int(area.height))
        options.width = size.width
        options.height = size.height
        guard allowed(),
            let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: options),
            await current() == initial, let picture = try? WindowPictures.encode(image), allowed()
        else { return nil }
        return LocalToolPicture(data: picture.jpeg, mimeType: "image/jpeg", view: nil)
    }
}

extension TaskScreenReader {
    /// A read-only overview must never create a live view or copy focus metadata.
    @MainActor package static func voiceOverview(pid: pid_t) async -> (TaskScreen, Data)? {
        guard RunningApps.isFrontmost(pid), let app = try? RunningApps.app(pid: pid),
            let image = await VoiceAppOverview.capture(pid: pid), image.view == nil,
            image.mimeType == "image/jpeg", !image.data.isEmpty,
            !Task.isCancelled, AXIsProcessTrusted(), WindowPictures.allowed, !IsSecureEventInputEnabled(),
            RunningApps.isFrontmost(pid), let current = try? RunningApps.app(pid: pid),
            current.bundleID == app.bundleID, current.name == app.name
        else { return nil }
        let screen = TaskScreen(app: app.name, bundleID: app.bundleID, window: nil, focused: nil, selection: nil)
        return (screen, image.data)
    }
}
