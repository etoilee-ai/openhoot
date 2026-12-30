import AppKit
import Carbon.HIToolbox
import OpenHootInterface
import ScreenCaptureKit
import Vision

/// Local screen context bound to one recording. The optional window trial uses only
/// the original front window. The ordinary reader is confined to the editor column.
package enum DictationContextReader {
    package enum Source: String, Sendable {
        case accessibility, ocr, windowOCR
    }

    package struct Snapshot: Sendable {
        package let lines: [String]
        package let source: Source
        package let target: Target
    }

    package struct Target: Sendable {
        let origin: CaptureOrigin
        let layout: Layout

        @MainActor package func frontmost() -> Bool {
            guard DictationContextReader.active(layout.pid) else { return false }
            guard layout.windowID != nil else { return true }
            return AppPreferences.mayReadFrontWindow() && WindowPictures.allowed
                && currentWindow(for: layout.pid, unknownFocus: layout.unknownFocus) == layout
        }

        /// The caller starts this check at release, while ASR is finishing. Never wait
        /// for a window to become available again or redirect to another editor.
        @MainActor package func isCurrent() async -> Bool {
            if layout.windowID != nil {
                return await probeWindow(origin, unknownFocus: layout.unknownFocus).failure(for: layout) == nil
            }
            return await DictationContextReader.probe(origin).failure(for: layout) == nil
        }
    }

    // Keep only an immutable reference for equality checks. Never perform AX queries
    // through this handle or pass it to the model.
    private struct WindowIdentity: @unchecked Sendable, Equatable {
        let element: AXUIElement

        static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.element, rhs.element) }
    }

    struct Layout: Sendable, Equatable {
        private let identity: WindowIdentity?
        let pid: pid_t
        let window: CGRect
        let editor: CGRect?
        let region: CGRect
        let windowID: CGWindowID?
        let unknownFocus: Bool

        init?(pid: pid_t, window: CGRect, id: CGWindowID, unknownFocus: Bool) {
            guard pid > 0, id != kCGNullWindowID, Self.usable(window) else { return nil }
            identity = nil
            self.pid = pid
            self.window = window
            editor = nil
            region = window
            windowID = id
            self.unknownFocus = unknownFocus
        }

        init?(pid: pid_t, window: CGRect, editor: CGRect, owner: AXUIElement? = nil) {
            guard pid > 0, Self.usable(window), Self.usable(editor), window.contains(editor),
                editor.width >= 100, editor.height < window.height / 2
            else { return nil }
            let width = editor.width
            let bottom = editor.minY - 4
            // Follow the editor column to the top of the visible body. Never extend into side columns.
            let top = window.minY + 60
            guard bottom - top >= 24 else { return nil }
            windowID = nil
            unknownFocus = false
            identity = owner.map { WindowIdentity(element: $0) }
            self.pid = pid
            self.window = window
            self.editor = editor
            region = CGRect(x: editor.minX, y: top, width: width, height: bottom - top)
        }

        func sameWindow(as other: Layout) -> Bool {
            pid == other.pid && identity == other.identity && windowID == other.windowID
        }

        func owns(_ element: AXUIElement) -> Bool {
            identity == WindowIdentity(element: element)
        }

        static func usable(_ rect: CGRect) -> Bool {
            !rect.isEmpty && !rect.isInfinite && rect.minX.isFinite && rect.minY.isFinite
                && rect.maxX.isFinite && rect.maxY.isFinite
        }

        func matches(windowFrame: CGRect) -> Bool {
            abs(windowFrame.minX - window.minX) <= 1 && abs(windowFrame.minY - window.minY) <= 1
                && abs(windowFrame.width - window.width) <= 1 && abs(windowFrame.height - window.height) <= 1
                && windowFrame.contains(region)
        }

        func containsLabel(_ box: CGRect, clip: CGRect, hidden: Bool?, visible: Bool?) -> Bool {
            hidden != true && visible != false && Self.usable(box) && region.contains(box) && clip.contains(box)
        }
    }

    @MainActor static func active(_ pid: pid_t) -> Bool {
        pid > 0 && pid != getpid() && !Task.isCancelled && !IsSecureEventInputEnabled()
            && AXIsProcessTrusted() && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    enum Failure: String, Error {
        case cancelled, inactive, secureInput, focusUnverified, windowChanged, geometryChanged, axUnavailable,
            unsafeRegion
        case partial, noLines, captureFailed, recognitionFailed, permissionDenied
        case systemAlert, windowUnavailable

        var canRetry: Bool { self == .geometryChanged || self == .axUnavailable }
    }

    enum Probe: Sendable {
        case found(Layout)
        case rejected(Failure)

        func failure(for expected: Layout) -> Failure? {
            switch self {
            case .rejected(let reason): return reason
            case .found(let layout):
                guard expected.sameWindow(as: layout) else { return .windowChanged }
                return expected == layout ? nil : .geometryChanged
            }
        }
    }

    /// The owner can let Vision finish a frame taken during speech, but must not
    /// begin another read once the person releases the shortcut.
    @MainActor final class WindowFrame {
        var captured = false
        var sealed = false
    }

    @MainActor static func read(
        from origin: CaptureOrigin, allowOCR: Bool = true, trace: ContextTrace? = nil, windowOnly: Bool = false,
        frame: WindowFrame? = nil
    ) async -> Snapshot? {
        let field = await origin.field.value
        let preferWindow = allowOCR && AppPreferences.mayReadFrontWindow()
        if preferWindow && WindowPictures.allowed {
            guard let pid = origin.pid, active(pid), field.pid == pid,
                let layout = currentWindow(for: pid, unknownFocus: windowOnly)
            else {
                trace?.entry.scanEnd = "noFrontWindow"
                InputDiagnostics.record("context", "noFrontWindow")
                return nil
            }
            let result = await readWindow(
                origin: origin, original: layout, frame: frame, trace: trace,
                measure: { await probeWindow(origin, unknownFocus: windowOnly) },
                retry: { try await Task.sleep(for: .milliseconds(120)) },
                capture: { try await recognize($0, frame: frame, timing: trace?.timing) })
            switch result {
            case .success(let snapshot): return snapshot
            case .failure(.noLines), .failure(.captureFailed), .failure(.recognitionFailed): break
            case .failure: return nil
            }
        }
        guard !windowOnly, frame?.sealed != true, !Task.isCancelled else { return nil }
        frame?.captured = false
        return await readBound(
            origin: origin, trace: trace, measure: { await probe(origin) },
            inspect: { layout in
                await field.readScreen { editor in accessibleLines(in: layout, editor: editor) }
            },
            retry: { try await Task.sleep(for: .milliseconds(150)) },
            mayCapture: { allowOCR && !preferWindow && WindowPictures.allowed },
            recognize: { try await recognize($0) })
    }

    /// A system dialog can take keyboard focus during local OCR. It is never a capture target.
    /// A different application, even one with a similar name, ends the read.
    static func windowActivityFailure(
        pid: pid_t, frontPID: pid_t?, bundleID: @autoclosure () -> String?, executable: @autoclosure () -> String?
    ) -> Failure? {
        if frontPID == pid { return nil }
        if bundleID() == "com.apple.UserNotificationCenter",
            executable()
                == "/System/Library/CoreServices/UserNotificationCenter.app/Contents/MacOS/UserNotificationCenter"
        {
            return .systemAlert
        }
        return .inactive
    }

    @MainActor private static func windowActivityFailure(_ pid: pid_t) -> Failure? {
        guard !Task.isCancelled else { return .cancelled }
        guard !IsSecureEventInputEnabled() else { return .secureInput }
        guard AXIsProcessTrusted() else { return .permissionDenied }
        guard pid > 0, pid != getpid() else { return .inactive }
        let front = NSWorkspace.shared.frontmostApplication
        return windowActivityFailure(
            pid: pid, frontPID: front?.processIdentifier, bundleID: front?.bundleIdentifier,
            executable: front?.executableURL?.path)
    }

    @MainActor private static func probeWindow(_ origin: CaptureOrigin, unknownFocus: Bool) async -> Probe {
        guard let pid = origin.pid else { return .rejected(.inactive) }
        if let failure = windowActivityFailure(pid) { return .rejected(failure) }
        let field = await origin.field.value
        guard field.pid == pid else { return .rejected(.focusUnverified) }
        if unknownFocus {
            guard await field.sameWindowFocus(allowUnknown: true) else { return .rejected(.focusUnverified) }
        } else {
            switch await field.checkFocus() {
            case .current: break
            case .unavailable: return .rejected(.axUnavailable)
            case .rejected: return .rejected(.focusUnverified)
            }
        }
        guard AppPreferences.mayReadFrontWindow(), WindowPictures.allowed else { return .rejected(.permissionDenied) }
        if let failure = windowActivityFailure(pid) { return .rejected(failure) }
        guard let layout = currentWindow(for: pid, unknownFocus: unknownFocus) else {
            return .rejected(.windowUnavailable)
        }
        return .found(layout)
    }

    /// A single missing AX reply after OCR used to discard the entire recording's context.
    /// Never reuse an unverified frame. Retry only while speaking, in the same window and editor.
    @MainActor static func readWindow(
        origin: CaptureOrigin, original: Layout, frame: WindowFrame?, trace: ContextTrace?,
        measure: () async -> Probe, retry: () async throws -> Void, capture: (Target) async throws -> [String]?
    ) async -> Result<Snapshot, Failure> {
        var recoveringAlert = false
        for attempt in 1...2 {
            var stage = "before"
            do {
                if attempt > 1 { try await retry() }
                guard !Task.isCancelled, frame?.sealed != true else { throw Failure.cancelled }
                trace?.entry.windowAttempts = attempt
                var probe = await measure()
                // Only the OS alert may delay a retry (at most 20 × 120 ms during speech).
                // These probes check ownership only until the original app is frontmost again.
                if recoveringAlert {
                    stage = "resume"
                    for _ in 1..<20 {
                        // AX and the window list can lag the foreground transition by one tick.
                        guard case .rejected(let reason) = probe,
                            reason == .systemAlert || reason == .windowUnavailable || reason == .axUnavailable
                        else { break }
                        try await retry()
                        guard !Task.isCancelled, frame?.sealed != true else { throw Failure.cancelled }
                        probe = await measure()
                    }
                }
                let layout: Layout
                switch probe {
                case .found(let current): layout = current
                case .rejected(let failure): throw failure
                }
                guard original.windowID != nil, original.sameWindow(as: layout) else { throw Failure.windowChanged }
                guard !Task.isCancelled, frame?.sealed != true else { throw Failure.cancelled }
                let target = Target(origin: origin, layout: layout)
                stage = "capture"
                let lines = try await capture(target) ?? []
                trace?.entry.recognizedLines = lines.count
                stage = "after"
                guard !Task.isCancelled else { throw Failure.cancelled }
                if let failure = await measure().failure(for: layout) { throw failure }
                guard !Task.isCancelled else { throw Failure.cancelled }
                guard !lines.isEmpty else { throw Failure.noLines }
                trace?.entry.scanEnd = Source.windowOCR.rawValue
                return .success(Snapshot(lines: lines, source: .windowOCR, target: target))
            } catch {
                let failure: Failure =
                    (Task.isCancelled || error is CancellationError)
                    ? .cancelled : (error as? Failure ?? .captureFailed)
                let reason = stage + "." + failure.rawValue
                trace?.update {
                    $0.scanEnd = failure.rawValue
                    $0.windowFailure = reason
                }
                InputDiagnostics.record("context", "windowAttempt=\(attempt) failed=\(reason)")
                guard attempt == 1, !Task.isCancelled, frame?.sealed != true,
                    failure.canRetry || failure == .noLines || failure == .captureFailed
                        || failure == .recognitionFailed || failure == .systemAlert || failure == .windowUnavailable
                else { return .failure(failure) }
                recoveringAlert = failure == .systemAlert
                frame?.captured = false
            }
        }
        return .failure(.cancelled)
    }

    /// A renderer may resize its composer or time out on a frame query while AX
    /// is scanning. Discard the scan and allow one fresh read, in the original
    /// column or a smaller one. Never carry prior text through a failed check.
    @MainActor static func readBound(
        origin: CaptureOrigin, trace: ContextTrace? = nil, measure: () async -> Probe, inspect: (Layout) async -> Scan?,
        retry: () async throws -> Void, mayCapture: () -> Bool, recognize: (Target) async throws -> [String]?
    ) async -> Snapshot? {
        var original: Layout?
        for attempt in 0...1 {
            guard !Task.isCancelled else { return nil }
            if attempt > 0 {
                do { try await retry() } catch { return nil }
                guard !Task.isCancelled else { return nil }
            }
            let layout: Layout
            switch await measure() {
            case .rejected(let failure):
                trace?.entry.scanEnd = failure.rawValue
                InputDiagnostics.record("context", failure.rawValue)
                return nil
            case .found(let value): layout = value
            }
            guard !Task.isCancelled else { return nil }
            if let original {
                guard original.sameWindow(as: layout), original.region.contains(layout.region) else {
                    trace?.entry.scanEnd = "reacquisitionDenied"
                    InputDiagnostics.record("context", "reacquisitionDenied")
                    return nil
                }
            } else {
                original = layout
            }
            let target = Target(origin: origin, layout: layout)
            var reason = Failure.cancelled
            var partial = false
            let result = await collect(
                target: target,
                valid: {
                    if let failure = await measure().failure(for: layout) {
                        reason = failure
                        return false
                    }
                    return true
                },
                inspect: {
                    let scan = await inspect(layout)
                    trace?.entry.scanEnd = scan?.end.rawValue
                    partial = scan?.partial == true
                    reason = scan == nil ? .unsafeRegion : partial ? .partial : .noLines
                    return scan?.lines
                }, retry: retry, mayCapture: mayCapture,
                recognize: {
                    do { return try await recognize(target) } catch let failure as Failure {
                        reason = failure
                        return nil
                    }
                })
            if Task.isCancelled { reason = .cancelled }
            if result == nil { trace?.entry.scanEnd = reason.rawValue }
            if result == nil || reason == .partial || Task.isCancelled {
                InputDiagnostics.record("context", reason.rawValue)
            }
            guard !Task.isCancelled else { return nil }
            if result != nil || partial || !reason.canRetry { return result }
        }
        return nil
    }

    @MainActor static func collect(
        target: Target, valid: () async -> Bool, inspect: () async -> [String]?,
        retry: () async throws -> Void, mayCapture: () -> Bool, recognize: () async throws -> [String]?
    ) async -> Snapshot? {
        // An Electron or WebKit tree can be empty immediately after focus. Retry once
        // during recording. A release cancels the retry instead of blocking delivery.
        for attempt in 0...1 {
            if attempt > 0 {
                do { try await retry() } catch { return nil }
                guard await valid() else { return nil }
            }
            guard !Task.isCancelled, let lines = await inspect(), !Task.isCancelled, await valid(), !Task.isCancelled
            else { return nil }
            if !lines.isEmpty { return Snapshot(lines: lines, source: .accessibility, target: target) }
        }
        guard !Task.isCancelled, mayCapture(), let lines = try? await recognize(),
            !lines.isEmpty, !Task.isCancelled, await valid(), mayCapture()
        else { return nil }
        return Snapshot(lines: lines, source: .ocr, target: target)
    }

    /// A privacy classification obtained later must not make a different control eligible.
    @MainActor static func probe(_ origin: CaptureOrigin) async -> Probe {
        guard !IsSecureEventInputEnabled() else { return .rejected(.secureInput) }
        guard let pid = origin.pid, active(pid) else { return .rejected(.inactive) }
        let result = await layout(for: origin)
        guard active(pid) else { return .rejected(.inactive) }
        return result
    }

    static func layout(for origin: CaptureOrigin) async -> Probe {
        let field = await origin.field.value
        guard let pid = origin.pid, field.pid == pid else { return .rejected(.focusUnverified) }
        switch await field.checkFocus() {
        case .rejected: return .rejected(.focusUnverified)
        case .unavailable: return .rejected(.axUnavailable)
        case .current: break
        }
        let result: Probe? = await field.readScreen { editor in
            guard
                let values = editor.attributeValues(
                    [kAXRoleAttribute, "AXEditable", kAXEnabledAttribute, kAXWindowAttribute], timeout: 0.04)
            else { return .rejected(.axUnavailable) }
            guard let role = values[0] as? String, values[2] as? Bool != false,
                role == kAXTextAreaRole || role == kAXTextFieldRole || values[1] as? Bool == true,
                CFGetTypeID(values[3]) == AXUIElementGetTypeID()
            else { return .rejected(.unsafeRegion) }
            let owner = values[3] as! AXUIElement
            guard let editorFrame = frame(editor), let window = frame(owner) else { return .rejected(.axUnavailable) }
            guard let layout = Layout(pid: pid, window: window, editor: editorFrame, owner: owner)
            else { return .rejected(.unsafeRegion) }
            var display = CGDirectDisplayID()
            var count: UInt32 = 0
            guard CGGetDisplaysWithRect(layout.region, 1, &display, &count) == .success, count == 1,
                CGDisplayBounds(display).contains(layout.region)
            else { return .rejected(.unsafeRegion) }
            return .found(layout)
        }
        return result ?? .rejected(.focusUnverified)
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let values = element.attributeValues([kAXPositionAttribute, kAXSizeAttribute], timeout: 0.04),
            CFGetTypeID(values[0]) == AXValueGetTypeID(), CFGetTypeID(values[1]) == AXValueGetTypeID(),
            AXValueGetValue(values[0] as! AXValue, .cgPoint, &origin),
            AXValueGetValue(values[1] as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    enum Scope: String, Sendable {
        case body, toolbar, boundary, expired, unsafe
    }

    struct Scan: Sendable {
        let lines: [String]
        let end: Scope
        var partial: Bool { end != .body }

        /// Only a complete scan may return [] and authorize the retry / OCR path.
        init?(_ texts: [(CGFloat, String)], end: Scope) {
            guard end != .unsafe else { return nil }
            lines = VisibleBody.nearest(texts)
            self.end = end
            if partial && lines.isEmpty { return nil }
        }
    }

    /// Hit testing bounds work independently of the length of the chat. Only read fully
    /// contained static labels. A different owner, an editor or a secure control vetoes OCR.
    private static func accessibleLines(in layout: Layout, editor: AXUIElement) -> Scan? {
        guard let window = TextInsertion.readFocus(editor, kAXWindowAttribute, 0.04),
            CFGetTypeID(window) == AXUIElementGetTypeID(), layout.owns(window as! AXUIElement)
        else { return nil }
        let region = layout.region
        // A timeout on the system-wide handle would change AX behavior for every
        // other feature, including verified paste. Keep short timeouts element-local.
        let system = AXUIElementCreateSystemWide()
        var seen = [AXUIElement]()
        var collected = [AXUIElement]()
        var anchors = [editor]
        var approved = [AXUIElement]()
        var end = Scope.body
        var skippedToolbar = false
        var texts = [(CGFloat, String)]()
        let deadline = ContinuousClock.now + .milliseconds(350)
        // A label inside a second editor or a navigation list can itself look static.
        // Check ancestry before reading its value or allowing the same region through OCR.
        func ancestry(_ element: AXUIElement) -> Scope {
            var current = element
            var path = [AXUIElement]()
            for _ in 0..<32 {
                guard !Task.isCancelled, !IsSecureEventInputEnabled() else { return .unsafe }
                guard ContinuousClock.now < deadline else { return .expired }
                if CFEqual(current, window) || approved.contains(where: { CFEqual($0, current) }) {
                    approved.append(contentsOf: path)
                    return .body
                }
                guard let parent = TextInsertion.readFocus(current, kAXParentAttribute, 0.025),
                    CFGetTypeID(parent) == AXUIElementGetTypeID()
                else { return .unsafe }
                path.append(current)
                current = parent as! AXUIElement
                if CFEqual(current, window) || approved.contains(where: { CFEqual($0, current) }) { continue }
                guard
                    let info = current.attributeValues(
                        [kAXRoleAttribute, kAXSubroleAttribute, "AXEditable", "AXHidden", "AXVisible"], timeout: 0.025),
                    let role = info[0] as? String,
                    info[3] as? Bool != true, info[4] as? Bool != false
                else { return .unsafe }
                let scope = scopeFor(role: role, editable: info[2] as? Bool == true, subrole: info[1] as? String)
                if scope != .body { return scope }
            }
            return .unsafe
        }
        func collect(_ element: AXUIElement, box: CGRect) {
            guard end == .body else { return }
            end = ancestry(element)
            guard end == .body else { return }
            guard !Task.isCancelled, !IsSecureEventInputEnabled(),
                !collected.contains(where: { CFEqual($0, element) }),
                let attributes = element.attributeValues([kAXValueAttribute, kAXTitleAttribute], timeout: 0.04),
                let text = attributes.compactMap({ $0 as? String }).first(where: { !$0.isEmpty })
            else { return }
            collected.append(element)
            texts.append((box.maxY, text))
        }
        let step = max(16, region.height / 22)
        rows: for y in stride(from: region.maxY - 8, through: region.minY, by: -step) {
            for fraction: CGFloat in [0.1, 0.45, 0.82] {
                guard !Task.isCancelled, !IsSecureEventInputEnabled() else { return nil }
                guard ContinuousClock.now < deadline else {
                    end = .expired
                    break rows
                }
                var element: AXUIElement?
                let x = region.minX + fraction * region.width
                guard AXUIElementCopyElementAtPosition(system, Float(x), Float(y), &element) == .success,
                    let element
                else { return nil }
                if seen.contains(where: { CFEqual(element, $0) }) { continue }
                seen.append(element)
                var owner: pid_t = 0
                guard AXUIElementGetPid(element, &owner) == .success, owner == layout.pid,
                    let info = element.attributeValues(
                        [
                            kAXRoleAttribute, kAXSubroleAttribute, "AXEditable", kAXWindowAttribute, "AXHidden",
                            "AXVisible",
                        ],
                        timeout: 0.04),
                    let role = info[0] as? String,
                    CFEqual(element, window)
                        || (CFGetTypeID(info[3]) == AXUIElementGetTypeID() && CFEqual(window, info[3]))
                else { return nil }
                let scope = scopeFor(role: role, editable: info[2] as? Bool == true, subrole: info[1] as? String)
                end = scope == .body ? ancestry(element) : scope
                // A formatting toolbar can sit immediately above the editor. Skip its
                // controls, never OCR through it, and stop at chrome above the body.
                if end == .toolbar && texts.isEmpty {
                    skippedToolbar = true
                    end = .body
                    continue
                }
                guard end == .body else { break rows }
                guard role == kAXStaticTextRole, let box = frame(element),
                    layout.containsLabel(box, clip: region, hidden: info[4] as? Bool, visible: info[5] as? Bool)
                else { continue }
                anchors.append(element)
                if box.contains(CGPoint(x: x, y: y)) {
                    collect(element, box: box)
                    guard end == .body else { break rows }
                }
            }
        }
        // Chromium hit testing can return the previous hit while its renderer updates.
        // Supplement it from nearby groups, without expanding the captured rectangle.
        if end == .body {
            let result = supplement(
                anchors: anchors, layout: layout, window: window as! AXUIElement, deadline: deadline
            ) { item, box in
                collect(item, box: box)
                return end
            }
            end = result
        }
        guard !Task.isCancelled, !IsSecureEventInputEnabled() else { return nil }
        if end == .body && ContinuousClock.now >= deadline { end = .expired }
        if end == .body && skippedToolbar { end = .toolbar }
        return Scan(texts, end: end)
    }

    private static func supplement(
        anchors: [AXUIElement], layout: Layout, window: AXUIElement, deadline: ContinuousClock.Instant,
        collect: (AXUIElement, CGRect) -> Scope
    ) -> Scope {
        var end = Scope.body
        var complete = true
        var visited = [AXUIElement]()
        var roots = [AXUIElement]()
        let groups = [kAXGroupRole, kAXScrollAreaRole, kAXListRole, kAXRowRole, kAXCellRole, "AXWebArea"]
        func eligible() -> Bool {
            end == .body && !Task.isCancelled && !IsSecureEventInputEnabled()
                && visited.count < 144 && ContinuousClock.now < deadline
        }
        func inspect(_ item: AXUIElement, clip: CGRect, depth: Int) {
            guard eligible(), !visited.contains(where: { CFEqual($0, item) }) else { return }
            visited.append(item)
            var pid: pid_t = 0
            guard AXUIElementGetPid(item, &pid) == .success, pid == layout.pid else {
                end = .unsafe
                return
            }
            guard let box = frame(item) else {
                complete = false
                return
            }
            guard Layout.usable(box), clip.intersects(box) else { return }
            guard
                let attrs = item.attributeValues(
                    [kAXRoleAttribute, kAXSubroleAttribute, "AXEditable", kAXWindowAttribute, "AXHidden", "AXVisible"],
                    timeout: 0.03),
                let role = attrs[0] as? String, CFEqual(attrs[3], window)
            else {
                end = .unsafe
                return
            }
            guard attrs[4] as? Bool != true, attrs[5] as? Bool != false else { return }
            let scope = scopeFor(role: role, editable: attrs[2] as? Bool == true, subrole: attrs[1] as? String)
            if scope == .toolbar {
                complete = false
                return
            }
            guard scope == .body else {
                end = scope
                return
            }
            guard attrs[2] as? Bool != true else { return }
            if role == kAXStaticTextRole,
                layout.containsLabel(box, clip: clip, hidden: attrs[4] as? Bool, visible: attrs[5] as? Bool)
            {
                end = collect(item, box)
                return
            }
            guard depth > 0, groups.contains(role) else { return }
            let visible = clip.intersection(box)
            for key in [kAXVisibleChildrenAttribute, kAXChildrenAttribute] {
                var values: CFArray?
                let status = AXUIElementCopyAttributeValues(item, key as CFString, 0, 48, &values)
                if status == .attributeUnsupported || status == .noValue { continue }
                guard status == .success, let children = values as? [AXUIElement] else {
                    complete = false
                    return
                }
                for child in children.reversed() {
                    guard eligible() else { return }
                    inspect(child, clip: visible, depth: depth - 1)
                }
                return
            }
        }
        for anchor in anchors.prefix(5) {
            var current = anchor
            for _ in 0..<3 {
                guard eligible(), let parent = TextInsertion.readFocus(current, kAXParentAttribute, 0.03),
                    CFGetTypeID(parent) == AXUIElementGetTypeID(), !CFEqual(parent, window),
                    !roots.contains(where: { CFEqual($0, parent) })
                else { break }
                current = parent as! AXUIElement
                roots.append(current)
                inspect(current, clip: layout.region, depth: 4)
            }
        }
        if end != .body { return end }
        if visited.count >= 144 { return .expired }
        return complete ? .body : .boundary
    }

    static func scopeFor(role: String, editable: Bool, subrole: String? = nil) -> Scope {
        if subrole == kAXSecureTextFieldSubrole
            || [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole, "AXSearchField"].contains(role)
            || (editable && ![kAXToolbarRole, kAXButtonRole, kAXMenuButtonRole].contains(role))
        {
            return .unsafe
        }
        if [kAXOutlineRole, "AXSourceList"].contains(role)
            || ["AXSourceList", "AXSidebar", "AXLandmarkNavigation", "AXLandmarkSearch", "AXLandmarkComplementary"]
                .contains(subrole ?? "")
        {
            return .boundary
        }
        return role == kAXToolbarRole ? .toolbar : .body
    }

    static func blocksRead(role: String, editable: Bool, subrole: String? = nil) -> Bool {
        let scope = scopeFor(role: role, editable: editable, subrole: subrole)
        return scope == .unsafe || scope == .boundary
    }

    private static func currentWindow(for pid: pid_t, unknownFocus: Bool) -> Layout? {
        guard
            let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        return frontWindow(in: windows, pid: pid, unknownFocus: unknownFocus)
    }

    /// The frontmost ordinary window must belong to the recording's process.
    /// Never search behind it for a different window owned by the same app.
    static func frontWindow(in windows: [[String: Any]], pid: pid_t, unknownFocus: Bool) -> Layout? {
        for entry in windows {
            guard entry[kCGWindowLayer as String] as? Int == 0,
                (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                frame.width > 1, frame.height > 1
            else { continue }
            guard entry[kCGWindowOwnerPID as String] as? pid_t == pid,
                let id = entry[kCGWindowNumber as String] as? CGWindowID
            else { return nil }
            return Layout(pid: pid, window: frame, id: id, unknownFocus: unknownFocus)
        }
        return nil
    }

    /// Capture only the specified window or display crop. Vision consumes the
    /// frame directly in memory. The reviewer never receives screen pixels.
    private static func recognize(
        _ target: Target, frame: WindowFrame? = nil, timing: ContextTiming? = nil
    ) async throws -> [String]? {
        let layout = target.layout
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let matches = content.windows.filter {
            $0.owningApplication?.processID == layout.pid && $0.windowLayer == 0 && $0.isOnScreen
                && (layout.windowID == nil || $0.windowID == layout.windowID) && layout.matches(windowFrame: $0.frame)
        }
        guard WindowPictures.allowed else { throw Failure.permissionDenied }
        guard matches.count == 1, let window = matches.first else { throw Failure.captureFailed }
        let filter: SCContentFilter
        let config = SCStreamConfiguration()
        if layout.windowID != nil {
            if let failure = await probeWindow(target.origin, unknownFocus: layout.unknownFocus).failure(for: layout) {
                throw failure
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            config.ignoreShadowsSingleWindow = true
        } else {
            guard let display = content.displays.first(where: { $0.frame.contains(layout.region) }) else { return nil }
            if let failure = await probe(target.origin).failure(for: layout) { throw failure }
            filter = SCContentFilter(display: display, including: [window])
            config.sourceRect = layout.region.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        }
        guard !Task.isCancelled, await frame?.sealed != true else { throw Failure.cancelled }
        guard WindowPictures.allowed else { throw Failure.permissionDenied }
        let scale = min(CGFloat(filter.pointPixelScale), 2, 4096 / max(layout.region.width, layout.region.height))
        config.width = Int(layout.region.width * scale)
        config.height = Int(layout.region.height * scale)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard !Task.isCancelled else { return nil }
        timing?.mark("windowCaptured")
        if let frame { await MainActor.run { frame.captured = true } }
        guard !Task.isCancelled else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { throw Failure.recognitionFailed }
        timing?.mark("windowRecognized")
        guard !Task.isCancelled else { return nil }
        if layout.windowID != nil {
            let rows = (request.results ?? []).sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
            return VisibleBody.window(rows.compactMap { $0.topCandidates(1).first?.string })
        }
        // Vision uses a bottom-left origin, the opposite of AX screen coordinates.
        return VisibleBody.nearest(
            (request.results ?? []).compactMap {
                guard let text = $0.topCandidates(1).first?.string else { return nil }
                return (-$0.boundingBox.minY, text)
            })
    }
}
