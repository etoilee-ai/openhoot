import ApplicationServices
import Carbon.HIToolbox
import Foundation
import OpenHootConnectorContracts

/// These are the only fields read while walking the foreground window. Never ask for the value,
/// selection or child text, even for an element whose role we have not yet learned.
struct VoiceAXNode: Equatable {
    static let pressable: Set<String> = ["button", "link", "checkbox", "radio", "tab"]
    static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        "AXPlaceholderValue", kAXEnabledAttribute, kAXFocusedAttribute, kAXSelectedAttribute,
        kAXPositionAttribute, kAXSizeAttribute, kAXWindowAttribute, kAXParentAttribute,
        kAXIdentifierAttribute, "AXDOMIdentifier", kAXHiddenAttribute,
    ]
    let role: String
    let subrole: String?
    let title: String?
    let detail: String?
    let placeholder: String?
    let enabled: Bool?
    let focused: Bool?
    let selected: Bool?
    let frame: CGRect?
    let window: ElementKey?
    let parent: ElementKey?
    let identifier: String?
    let domID: String?

    init?(_ fields: [AnyObject]) {
        guard fields.count == Self.attributes.count, let role = fields[0] as? String, !role.isEmpty,
            role != kAXSecureTextFieldSubrole,
            fields[1] as? String != kAXSecureTextFieldSubrole, fields[14] as? Bool != true
        else { return nil }
        self.role = role
        subrole = fields[1] as? String
        title = fields[2] as? String
        detail = fields[3] as? String
        placeholder = fields[4] as? String
        enabled = fields[5] as? Bool
        focused = fields[6] as? Bool
        selected = fields[7] as? Bool
        frame = AppElements.frame(position: fields[8], size: fields[9])
        window = AppElements.element(fields[10]).map { ElementKey(element: $0) }
        parent = AppElements.element(fields[11]).map { ElementKey(element: $0) }
        identifier = fields[12] as? String
        domID = fields[13] as? String
    }

    var kind: String { AppElement.kind(role: role, subrole: subrole) }

    func hitControl(_ hit: ElementKey, window expected: ElementKey, verifiedAncestor: Bool = false) -> ElementKey? {
        guard window == expected || (window == nil && verifiedAncestor) else { return nil }
        if [kAXStaticTextRole, kAXImageRole].contains(role) { return parent }
        return hit
    }

    func listed(ref: String, in clip: CGRect) -> AppElement? {
        guard AppElement.controls.contains(kind), kind != "password_field", enabled == true,
            let frame, frame.width > 0, frame.height > 0, clip.contains(CGPoint(x: frame.midX, y: frame.midY))
        else { return nil }
        let label = [title, detail].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        // Never turn an unlabelled button (possibly containing destructive child text) into an ordinary press.
        guard label != nil || (kind == "text_field" && placeholder?.isEmpty == false) else { return nil }
        var item = AppElement(ref: ref, kind: kind, label: label, placeholder: label == nil ? placeholder : nil)
        if focused == true { item.states.append("focused") }
        if selected == true { item.states.append("selected") }
        return item
    }
}

struct VoiceAXBinding {
    struct Scene: Equatable {
        let pid: pid_t
        let window: ElementKey
        let frame: CGRect
        let title: String?
        let document: String?
        let focus: ElementKey
    }

    let scene: Scene
    let control: ElementKey
    let node: VoiceAXNode
    let observed: ContinuousClock.Instant
    /// A coordinate converted to AX must still hit this exact control at dispatch.
    let point: CGPoint?

    func matches(_ current: Scene, node: VoiceAXNode, now: ContinuousClock.Instant = .now) -> Bool {
        // With the window and control frames both fixed, neither a scroll nor a window move can retarget a click.
        current == scene && node == self.node && now >= observed && now - observed < .seconds(15)
    }

    /// An AX action can move focus without changing the control or the page.
    func sameControl(as other: Self) -> Bool {
        control == other.control && scene.pid == other.scene.pid && scene.window == other.scene.window
            && scene.frame == other.scene.frame && scene.document == other.scene.document
            && scene.title == other.scene.title
            && node.frame == other.node.frame && node.role == other.node.role && node.subrole == other.node.subrole
            && node.identifier == other.node.identifier && node.domID == other.node.domID
            && node.parent == other.node.parent
            && node.title == other.node.title && node.detail == other.node.detail
            && node.selected == other.node.selected
            && node.enabled == other.node.enabled && node.placeholder == other.node.placeholder
    }

    enum Reply { case submitted, unsupported }

    @discardableResult
    static func checkReply(_ status: AXError) throws -> Reply {
        switch status {
        case .success: return .submitted
        case .actionUnsupported, .notImplemented: return .unsupported
        default:
            throw LocalToolOutcomeUnknown(
                "Accessibility did not confirm the outcome. Inspect without repeating the input.")
        }
    }
}

/// One local submission, independent of the ephemeral e-number used in the prompt.
/// A missing or ambiguous reply never changes into permission to send a click.
struct VoiceAXPress {
    enum Delivery { case unknown, submitted, mouse }
    let revision: UUID
    let invocation: UUID
    let target: VoiceAXBinding
    let sent: ContinuousClock.Instant
    let delivery: Delivery
    var reviewed = false

    func useMouse(
        for binding: VoiceAXBinding, revision: UUID, invocation: UUID, now: ContinuousClock.Instant = .now
    ) throws -> Bool {
        guard self.revision == revision, now - sent < .seconds(15), target.sameControl(as: binding) else {
            return false
        }
        // Only an independent coordinate decision from an actual post-action picture
        // may opt out of AX. A newly numbered #control is still the same target.
        guard delivery == .submitted, reviewed, self.invocation != invocation,
            binding.point != nil, binding.observed > sent
        else {
            throw LocalToolError("Input was already submitted here. Inspect the result. Do not repeat the press.")
        }
        return true
    }
}

extension AppElements {
    func rememberVoicePress(
        _ binding: VoiceAXBinding, receipt: VoiceControlReceipt?, delivery: VoiceAXPress.Delivery
    ) {
        guard let receipt else { return }
        let press = VoiceAXPress(
            revision: receipt.revision, invocation: receipt.invocation, target: binding, sent: .now, delivery: delivery)
        // A successful hit test is not a posted click. Only commit it on the matching native return.
        pendingVoiceClick = nil
        if delivery == .mouse { pendingVoiceClick = press } else { lastVoicePress = press }
    }

    func reviewVoicePress(_ invocation: UUID, changed: Bool) -> VoiceAXPress.Delivery? {
        if pendingVoiceClick?.invocation == invocation {
            lastVoicePress = pendingVoiceClick
            pendingVoiceClick = nil
        }
        guard let last = lastVoicePress, last.invocation == invocation else { return nil }
        if changed {
            lastVoicePress = nil
            return nil
        }
        lastVoicePress?.reviewed = true
        return last.delivery
    }

    /// A missing optional attribute is normal. An IPC failure is not proof that a field is safe.
    private func voiceValues(_ element: AXUIElement, _ attributes: [String]) -> [AnyObject]? {
        guard let fields = values(element, attributes, timeout: 0.04) else { return nil }
        for field in fields where CFGetTypeID(field) == AXValueGetTypeID() {
            let value = field as! AXValue
            guard AXValueGetType(value) == .axError else { continue }
            var error = AXError.success
            guard AXValueGetValue(value, .axError, &error),
                error == .noValue || error == .attributeUnsupported || error == .notImplemented
            else { return nil }
        }
        return fields
    }

    private func voiceScene(_ pid: pid_t, exposeTree: Bool = false) throws -> VoiceAXBinding.Scene {
        try Task.checkCancellation()
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier, !IsSecureEventInputEnabled() else {
            throw DesktopView.stale
        }
        let app = AXUIElementCreateApplication(pid)
        if exposeTree {
            guard voiceValues(app, [kAXFrontmostAttribute])?.first as? Bool == true else { throw DesktopView.stale }
            expose(app, wait: false)
        }
        // Use the same focus recovery for numbered controls and keyboard commands.
        guard let destination = try? VoiceKeyboardElement.destination(pid: pid),
            let focus = destination.focus?.object, owner(of: focus) == pid
        else { throw DesktopView.stale }
        let window = destination.window.object
        guard owner(of: window) == pid,
            let focused = voiceValues(focus, [kAXRoleAttribute, kAXSubroleAttribute, kAXWindowAttribute]),
            let role = focused[0] as? String, !role.isEmpty, role != kAXUnknownRole, role != kAXSecureTextFieldSubrole,
            focused[1] as? String != kAXSecureTextFieldSubrole,
            let info = voiceValues(
                window,
                [
                    kAXTitleAttribute, kAXDocumentAttribute, kAXPositionAttribute, kAXSizeAttribute,
                    kAXModalAttribute, kAXMinimizedAttribute,
                ]), info[4] as? Bool != true, info[5] as? Bool != true,
            let frame = Self.frame(position: info[2], size: info[3]), !frame.isEmpty, !frame.isInfinite
        else { throw DesktopView.stale }
        if !CFEqual(focus, window) {
            if let owner = Self.element(focused[2]) {
                guard CFEqual(owner, window) else { throw DesktopView.stale }
            } else {
                try verifyGestureHit(focus, window: window, pid: pid)
            }
        }
        return .init(
            pid: pid, window: ElementKey(element: window), frame: frame, title: info[0] as? String,
            document: info[1] as? String ?? (info[1] as? URL)?.absoluteString, focus: ElementKey(element: focus))
    }

    private func voiceNode(_ element: AXUIElement, in scene: VoiceAXBinding.Scene) -> VoiceAXNode? {
        guard owner(of: element) == scene.pid, let fields = voiceValues(element, VoiceAXNode.attributes),
            let node = VoiceAXNode(fields), node.window == nil || node.window == scene.window
        else { return nil }
        return node
    }

    /// Hit-test the system, not just the destination app. Only a control's own caption or icon can stand in for it.
    private func voiceHit(_ point: CGPoint, in scene: VoiceAXBinding.Scene, visual: Bool = false) -> ElementKey? {
        guard scene.frame.contains(point), point.x.isFinite, point.y.isFinite else { return nil }
        guard
            let hit = try? gestureHit(
                at: point, app: AXUIElementCreateApplication(scene.pid), window: scene.window.element,
                pid: scene.pid, allowAppHit: visual),
            let node = voiceNode(hit, in: scene)
        else { return nil }
        return node.hitControl(ElementKey(element: hit), window: scene.window, verifiedAncestor: visual)
    }

    func voiceControls(pid: pid_t) throws -> [AppElement] {
        voiceBindings.removeAll()
        let start = ContinuousClock.now
        let scene = try voiceScene(pid, exposeTree: true)
        var pending = [(scene.window.element, scene.frame)]
        var visited = Set<ElementKey>()
        var listed: [AppElement] = []
        var bindings: [String: VoiceAXBinding] = [:]
        while let (element, clip) = pending.popLast(), visited.count < 320, listed.count < 40,
            ContinuousClock.now - start < .milliseconds(150)
        {
            try Task.checkCancellation()
            let key = ElementKey(element: element)
            guard visited.insert(key).inserted, owner(of: element) == pid else { continue }
            var inner = clip
            if key != scene.window {
                guard let node = voiceNode(element, in: scene) else { continue }
                if let frame = node.frame, !frame.isEmpty, !clip.intersects(frame) { continue }
                if AppElement.controls.contains(node.kind) {
                    guard node.window == scene.window, let frame = node.frame,
                        var item = node.listed(ref: "", in: clip),
                        voiceHit(CGPoint(x: frame.midX, y: frame.midY), in: scene) == key
                    else { continue }
                    item.ref = freshRef()
                    bindings[item.ref] = .init(scene: scene, control: key, node: node, observed: start, point: nil)
                    listed.append(item)
                    continue
                }
                if [kAXStaticTextRole, kAXImageRole].contains(node.role) { continue }
                if ["AXScrollArea", "AXWebArea"].contains(node.role), let frame = node.frame, !frame.isEmpty {
                    inner = clip.intersection(frame)
                }
            }
            pending.append(contentsOf: children(element, max: 80).reversed().map { ($0, inner) })
        }
        guard try voiceScene(pid) == scene else { throw DesktopView.stale }
        voiceBindings = bindings
        return listed
    }

    /// Resolve the exact stored object, never a replacement with the same name, coordinates or identifier.
    func voiceTarget(_ ref: String) throws -> ElementTarget {
        guard let binding = voiceBindings[ref] else { throw ActInterruption.changed(ref) }
        do {
            let scene = try voiceScene(binding.scene.pid)
            let element = binding.control.element
            guard let node = voiceNode(element, in: scene), binding.matches(scene, node: node),
                let frame = node.frame, let shown = node.listed(ref: ref, in: scene.frame)
            else { throw ActInterruption.changed(ref) }
            var names: CFArray?
            let status = AXUIElementCopyActionNames(element, &names)
            let actions: [String]
            if status == .success, let available = names as? [String] {
                actions = available.sorted()
            } else if status == .notImplemented || status == .noValue {
                actions = []
            } else {
                // A timeout here does not establish that native actions are absent.
                throw ActInterruption.changed(ref)
            }
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard voiceHit(center, in: scene, visual: binding.point != nil) == binding.control,
                binding.point.map({ voiceHit($0, in: scene, visual: true) == binding.control }) ?? true,
                try voiceScene(scene.pid) == scene
            else { throw ActInterruption.changed(ref) }
            return ElementTarget(
                element: shown, pid: scene.pid, center: center, frame: frame, secure: false, actions: actions)
        } catch {
            voiceBindings.removeAll()
            throw error
        }
    }

    /// Optional conversion of an already reviewed visual click. Never substitute a default action for a field,
    /// a slider, an unlabelled control, a covered center or a press with uncertain support.
    func voicePress(
        at point: CGPoint, pid: pid_t, captured: ContinuousClock.Instant = .now
    ) throws -> ElementTarget? {
        let scene = try voiceScene(pid)
        guard let control = voiceHit(point, in: scene, visual: true), let node = voiceNode(control.element, in: scene)
        else { throw DesktopView.stale }
        if node.window == nil {
            try verifyGestureHit(control.element, window: scene.window.element, pid: pid)
        }
        guard VoiceAXNode.pressable.contains(node.kind) else { return nil }
        guard let frame = node.frame, frame.contains(point), node.enabled == true else { throw DesktopView.stale }
        guard node.listed(ref: "", in: scene.frame) != nil else { return nil }
        let ref = freshRef()
        voiceBindings = [ref: .init(scene: scene, control: control, node: node, observed: captured, point: point)]
        return try voiceTarget(ref)
    }
}
