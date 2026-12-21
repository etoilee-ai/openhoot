import AppKit
import Carbon.HIToolbox

/// A bounded hint for planning. Editable values are never read.
@MainActor
package enum SkydiveFocusContext {
    // Keep immutable handles on the desktop. CFEqual checks identity without reading
    // values or modifying the AX messaging timeout on another reader's handles.
    struct Anchor: @unchecked Sendable, Equatable {
        let window: AXUIElement
        let field: AXUIElement
        static func == (lhs: Self, rhs: Self) -> Bool {
            CFEqual(lhs.window, rhs.window) && CFEqual(lhs.field, rhs.field)
        }
    }

    /// A window without a focused element permits static, advisory evidence only.
    /// Keep it separate from the anchor used for input and workspace captures.
    struct MenuWindow: @unchecked Sendable, Equatable {
        let window: AXUIElement
        static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.window, rhs.window) }
    }

    package struct Info: Sendable, Equatable {
        package let pid: pid_t
        package let app: String
        package let bundle: String?
        package let title: String?
        package let focus: String?
        package let controls: [String]
        let controlRoles: [String]?
        var controlCenters: [String?]?
        package let secure: Bool
        var anchor: Anchor?
        var menuWindow: MenuWindow?
        var drawingSurface = false
        var location: SkydiveLocation?
        var webScope: SkydiveWebPage.Scope?
        var monitoredFieldHasText: Bool?

        var window: AXUIElement? { anchor?.window ?? menuWindow?.window }

        var nativeWindowCandidate: Bool {
            !secure && webScope == nil && location?.site == nil
                && (anchor == nil ? menuWindow != nil : drawingSurface)
        }

        func sameFocus(as other: Info) -> Bool {
            pid == other.pid && title == other.title && focus == other.focus
                && anchor == other.anchor && menuWindow == other.menuWindow
                && location == other.location && !secure && !other.secure
        }

        package init(
            pid: pid_t, app: String, bundle: String?, title: String? = nil, focus: String? = nil,
            controls: [String] = [], controlRoles: [String]? = nil, secure: Bool = false
        ) {
            self.pid = pid
            self.app = app
            self.bundle = bundle
            self.secure = secure
            self.title = secure ? nil : Self.brief(title, limit: 96)
            self.focus = secure ? nil : Self.brief(focus, limit: 72)
            var labels = [String]()
            if !secure {
                for raw in controls {
                    guard let label = Self.brief(raw), !labels.contains(label) else { continue }
                    labels.append(label)
                    if labels.count == 10 { break }
                }
            }
            self.controls = labels
            self.controlRoles =
                !secure && labels == controls && controlRoles?.count == labels.count ? controlRoles : nil
        }

        static func brief(_ raw: String?, limit: Int = 48) -> String? {
            guard let raw, raw.utf8.count <= 4 * limit else { return nil }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= limit,
                text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
            else { return nil }
            return text
        }

        // Some document windows only expose AXDocument. Use the local filename
        // without resolving the URL or opening anything on disk.
        static func windowTitle(_ title: String?, document: String?) -> String? {
            if let title = brief(title, limit: 96) { return title }
            guard let document, document.utf8.count <= 2048,
                let url = URL(string: document), url.isFileURL, (url.host ?? "").isEmpty,
                url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                !url.hasDirectoryPath, let leaf = brief(url.lastPathComponent, limit: 96),
                !leaf.hasPrefix("."), !leaf.contains("/"), !leaf.contains("@")
            else { return nil }
            return leaf
        }

        func validated(front: pid_t?, trusted: Bool, secureInput: Bool) -> Self? {
            guard pid > 0, pid != getpid(), front == pid else { return nil }
            if trusted && !secureInput { return self }
            return Self(pid: pid, app: app, bundle: bundle, secure: secure || secureInput)
        }
    }

    package static func read(includeNearby: Bool, learning: Bool = false) async -> Info? {
        await read(includeNearby: includeNearby, learning: learning, watching: nil)
    }

    static func read(
        includeNearby: Bool, learning: Bool, watching: Anchor?, checkWindow: Bool = false,
        observingWeb: Bool = false
    ) async -> Info? {
        guard !Task.isCancelled, let front = NSWorkspace.shared.frontmostApplication, front.isActive,
            !front.isTerminated, front.processIdentifier != getpid(),
            let name = front.localizedName ?? front.bundleIdentifier
        else { return nil }
        let app = Info(
            pid: front.processIdentifier, app: name, bundle: front.bundleIdentifier,
            secure: IsSecureEventInputEnabled())
        guard !app.secure, AXIsProcessTrusted() else { return app }
        let reader = Reader(app: app, deadline: .now + .milliseconds(80))
        let job = Task.detached(priority: .userInitiated) {
            reader.read(
                includeNearby: includeNearby, learning: learning, watching: watching, checkWindow: checkWindow,
                observingWeb: observingWeb)
        }
        let result = await withTaskCancellationHandler {
            await job.value
        } onCancel: {
            job.cancel()
        }
        guard !Task.isCancelled, front.isActive, !front.isTerminated else { return nil }
        return result?.validated(
            front: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            trusted: AXIsProcessTrusted(), secureInput: IsSecureEventInputEnabled())
    }

    /// Only query names for actionable roles. Text, rows, descriptions of editors
    /// and accessibility values can contain the user's document or chat history.
    struct Role {
        let nativeName: String
        let kind: String
        let secure: Bool
        let hidden: Bool
        init(_ role: String, subrole: String? = nil, protected: Bool = false, hidden: Bool = false) {
            nativeName = (role.hasPrefix("AX") ? String(role.dropFirst(2)) : role).lowercased()
            let tags = (role + " " + (subrole ?? "")).lowercased()
            secure = protected || tags.contains("secure") || tags.contains("password")
            self.hidden = hidden
            kind =
                subrole == "AXSearchField" || role == "AXSearchField"
                ? "search_field" : AppElement.kind(role: role, subrole: subrole)
        }

        var attributes: [String] {
            guard !secure, !hidden else { return [] }
            switch kind {
            case "button", "tab", "checkbox", "radio", "slider", "menu_item":
                return [kAXTitleAttribute, kAXDescriptionAttribute]
            case "search_field", "text_field": return [kAXPlaceholderValueAttribute]
            default: return []
            }
        }

        var container: Bool {
            !secure && !hidden
                && ["group", "toolbar", "splitgroup", "scrollarea", "region", "navigation"].contains(kind)
        }

        var drawingContainer: Bool {
            !secure && !hidden && ["window", "group", "layoutarea", "canvas", "unknown"].contains(nativeName)
        }
    }

    /// A process can return a per-attribute AX error for a remote focused
    /// element while still supporting the single-attribute query.
    nonisolated static func focusedElement(in application: AXUIElement, batched: AnyObject) -> AXUIElement? {
        focusResult(in: application, batched: batched).field
    }

    private nonisolated static func focusResult(
        in application: AXUIElement, batched: AnyObject
    ) -> (field: AXUIElement?, missing: Bool) {
        if CFGetTypeID(batched) == AXUIElementGetTypeID() { return ((batched as! AXUIElement), false) }
        guard !Task.isCancelled else { return (nil, false) }
        var field: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &field)
        guard status == .success, let field, CFGetTypeID(field) == AXUIElementGetTypeID()
        else { return (nil, status == .noValue || status == .attributeUnsupported) }
        return ((field as! AXUIElement), false)
    }

    struct Reader: Sendable {
        let app: Info
        let deadline: ContinuousClock.Instant

        /// Each AX call is separately bounded, including the last focus check.
        func prepare(_ node: AXUIElement) -> Bool {
            let remaining = (deadline - .now) / .milliseconds(1)
            guard !Task.isCancelled, remaining >= 1,
                AXUIElementSetMessagingTimeout(node, Float(min(remaining, 15) / 1000)) == .success
            else { return false }
            var owner: pid_t = 0
            return AXUIElementGetPid(node, &owner) == .success && owner == app.pid
        }

        func attributes(_ node: AXUIElement, _ names: [String]) -> [AnyObject]? {
            var values: CFArray?
            guard !names.isEmpty, prepare(node),
                AXUIElementCopyMultipleAttributeValues(node, names as CFArray, [], &values) == .success,
                let values = values as? [AnyObject], values.count == names.count
            else { return nil }
            return values
        }

        func element(_ raw: AnyObject) -> AXUIElement? {
            guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            return (raw as! AXUIElement)
        }

        func role(_ node: AXUIElement) -> Role? {
            guard
                let values = attributes(
                    node,
                    [kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent", "AXHidden", kAXEnabledAttribute]),
                let role = values[0] as? String
            else { return nil }
            return Role(
                role, subrole: values[1] as? String, protected: values[2] as? Bool == true,
                hidden: values[3] as? Bool == true || values[4] as? Bool == false)
        }

        func label(_ node: AXUIElement, role: Role) -> String? {
            guard let fields = attributes(node, role.attributes) else { return nil }
            return fields.lazy.compactMap { Info.brief($0 as? String) }.first
        }

        func children(_ node: AXUIElement, limit: Int = 12) -> [AXUIElement] {
            var children: CFArray?
            guard prepare(node),
                AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, limit, &children) == .success,
                let children = children as? [AnyObject]
            else { return [] }
            return children.compactMap(element)
        }

        struct NearbyLabel {
            let label: String
            let role: String
            var center: String?
        }

        // Include geometry in the existing label query. Do not add a second AX
        // traversal or read editable values to obtain a point.
        static func rect(_ fields: [AnyObject]) -> CGRect? {
            guard fields.count >= 2 else { return nil }
            let position = fields[fields.count - 2]
            let size = fields[fields.count - 1]
            var p = CGPoint.zero
            var s = CGSize.zero
            guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
                AXValueGetValue(position as! AXValue, .cgPoint, &p),
                AXValueGetValue(size as! AXValue, .cgSize, &s),
                p.x.isFinite, p.y.isFinite, s.width.isFinite, s.height.isFinite, s.width > 1, s.height > 1
            else { return nil }
            return CGRect(origin: p, size: s)
        }

        static func center(_ box: CGRect?, in window: CGRect?) -> String? {
            guard let box, let window, window.contains(box),
                let x = Int32(exactly: box.midX.rounded()), let y = Int32(exactly: box.midY.rounded())
            else { return nil }
            return "\(x),\(y)"
        }

        func nearbyLabels(window: AXUIElement, focused: AXUIElement, bounds: CGRect?) -> [NearbyLabel] {
            var nearby = [NearbyLabel]()
            var queue = [AXUIElement]()
            if let parent = attributes(focused, [kAXParentAttribute]).flatMap({ element($0[0]) }),
                !CFEqual(window, parent), role(parent)?.container == true
            {
                queue.append(contentsOf: children(parent))
            }
            queue.append(contentsOf: children(window))
            var index = 0
            while index < min(queue.count, 28), nearby.count < 10, !Task.isCancelled, .now < deadline {
                let node = queue[index]
                index += 1
                guard !CFEqual(node, focused), let semantic = role(node) else { continue }
                if semantic.container && queue.count < 28 { queue.append(contentsOf: children(node)) }
                let keys = semantic.attributes
                guard !keys.isEmpty,
                    let fields = attributes(node, keys + [kAXPositionAttribute, kAXSizeAttribute]),
                    let text = fields.prefix(keys.count).lazy.compactMap({ Info.brief($0 as? String) }).first
                else { continue }
                let point = Self.center(Self.rect(fields), in: bounds)
                if let index = nearby.firstIndex(where: { $0.label == text }) {
                    if nearby[index].center != point { nearby[index].center = nil }
                } else {
                    nearby.append(.init(label: text, role: semantic.kind, center: point))
                }
            }
            return nearby
        }

        /// A custom renderer may report the window itself or its content view
        /// as the focused element. Require a native, non-editable ancestry.
        /// Failure to locate a document alone must never authorize more pixels.
        private func drawsWindow(_ window: AXUIElement, focused: AXUIElement) -> Bool {
            var node = focused
            for _ in 0..<12 {
                guard
                    let row = attributes(
                        node,
                        [
                            kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent", "AXHidden", "AXEditable",
                            kAXParentAttribute,
                        ]), let name = row[0] as? String,
                    Role(name, subrole: row[1] as? String).drawingContainer,
                    row[2...4].allSatisfy(Self.absentOrFalse)
                else { return false }
                if CFEqual(node, window) { return name == kAXWindowRole }
                guard name != kAXWindowRole, let parent = element(row[5]) else { return false }
                node = parent
            }
            return false
        }

        static func absentOrFalse(_ value: AnyObject) -> Bool {
            if let flag = value as? Bool { return !flag }
            var error = AXError.failure
            return CFGetTypeID(value) == AXValueGetTypeID()
                && AXValueGetValue(value as! AXValue, .axError, &error)
                && (error == .noValue || error == .attributeUnsupported)
        }

        func read(
            includeNearby: Bool, learning: Bool = false, resampleFocus: Bool = true, watching: Anchor? = nil,
            checkWindow: Bool = false, observingWeb: Bool = false
        )
            -> Info?
        {
            let origin = AXUIElementCreateApplication(app.pid)
            let keys = [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute]
            guard let start = attributes(origin, keys), let window = element(start[0]) else { return app }
            let focusRead = SkydiveFocusContext.focusResult(in: origin, batched: start[1])
            guard let focused = focusRead.field else {
                var result = app
                if learning || checkWindow, focusRead.missing,
                    let role = role(window), role.kind == "window", !role.secure, !role.hidden,
                    let metadata = attributes(window, [kAXTitleAttribute, kAXDocumentAttribute] + Self.locationFields),
                    Self.allowsNativeMenu(metadata)
                {
                    result.menuWindow = MenuWindow(window: window)
                }
                return result
            }
            guard let kind = role(focused) else { return app }
            guard !kind.secure else { return app.validated(front: app.pid, trusted: true, secureInput: true) }
            let fields = [kAXTitleAttribute, kAXDocumentAttribute]
            let inspectSurface = checkWindow && kind.drawingContainer
            let keysForWindow = learning || observingWeb || inspectSurface ? fields + Self.locationFields : fields
            let metadata = attributes(
                window, keysForWindow + (includeNearby ? [kAXPositionAttribute, kAXSizeAttribute] : []))
            let title = Info.windowTitle(metadata?[0] as? String, document: metadata?[1] as? String)
            let focus = [kind.kind, label(focused, role: kind)].compactMap { $0 }.joined(separator: " ")
            // Reserve time for revalidating the window, field and secure-input
            // state even when the final node exhausts its AX messaging timeout.
            let scan = Reader(app: app, deadline: deadline - .milliseconds(25))
            let windowData = metadata.map { Array($0.prefix(keysForWindow.count)) }
            let drawingSurface =
                inspectSurface && windowData.map(Self.allowsNativeMenu) == true
                && scan.drawsWindow(window, focused: focused)
            let document =
                learning || observingWeb
                ? scan.location(window: window, focused: focused, metadata: windowData)
                : nil
            let location = document?.address
            let viewport =
                observingWeb && location?.site != nil
                ? document.flatMap {
                    scan.attributes($0.root, [kAXPositionAttribute, kAXSizeAttribute]).flatMap(Self.rect)
                } : nil
            let hasText: Bool?
            if learning, location != nil, !kind.hidden, ["text_field", "search_field"].contains(kind.kind),
                watching == Anchor(window: window, field: focused)
            {
                hasText = scan.hasCharacters(focused)
            } else {
                hasText = nil
            }
            let nearby =
                includeNearby
                ? scan.nearbyLabels(window: window, focused: focused, bounds: metadata.flatMap(Self.rect)) : []
            guard let end = attributes(origin, keys) else { return app }
            guard CFEqual(window, end[0]),
                let current = SkydiveFocusContext.focusedElement(in: origin, batched: end[1])
            else { return nil }
            // An intentional focus transfer can land during the tree scan.
            // Discard old labels and sample the new field within the original deadline.
            if !CFEqual(focused, current) {
                guard resampleFocus,
                    let fresh = read(
                        includeNearby: false, learning: learning, resampleFocus: false,
                        checkWindow: checkWindow, observingWeb: observingWeb),
                    let anchor = fresh.anchor, CFEqual(window, anchor.window)
                else { return nil }
                return fresh
            }
            guard let latest = role(focused), .now <= deadline else { return app }
            var result = Info(
                pid: app.pid, app: app.app, bundle: app.bundle, title: title,
                focus: focus, controls: nearby.map(\.label), controlRoles: nearby.map(\.role), secure: latest.secure)
            if !result.secure {
                if result.controlRoles != nil { result.controlCenters = nearby.map(\.center) }
                result.monitoredFieldHasText = !latest.hidden && latest.kind == kind.kind ? hasText : nil
                result.anchor = Anchor(window: window, field: focused)
                result.drawingSurface =
                    drawingSurface && latest.drawingContainer && latest.nativeName == kind.nativeName
                result.location = learning ? location : nil
                if let viewport, let location, !location.chrome, let site = location.site {
                    result.webScope = .init(pid: app.pid, navigation: site.navigation, viewport: viewport)
                }
            }
            return result
        }
    }
}
