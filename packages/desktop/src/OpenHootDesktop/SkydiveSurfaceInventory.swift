import ApplicationServices
import Foundation
import OpenHootContracts

/// Coordinates are ephemeral and only used to associate a physical mouse down
/// with a single recently observed command. Never serialize or replay a hit.
struct SkydiveSurfaceInventory: Sendable {
    struct Hit: Sendable {
        let command: SkydiveAffordance
        let bounds: CGRect
        var field: SkydiveFocusContext.Anchor?
    }

    /// A hardware click can open an editor directly. Accept only a new, unique
    /// native field in the same window, never an unrelated existing input.
    struct Activation {
        let source: SkydiveSurfaceInfo
        let time: ContinuousClock.Instant

        func accepts(
            _ command: SkydiveAffordance, in surface: SkydiveSurfaceInfo, now: ContinuousClock.Instant = .now
        ) -> Bool {
            guard now >= time, now - time < .seconds(2), !source.transient, !surface.transient,
                let window = source.windowID, window == surface.windowID,
                source.scope == surface.scope, source.kind == surface.kind, source.revision == surface.revision,
                source.page == surface.page
                    || (source.kind == .desktop && source.page == SkydiveSurfaceInfo.visualPage),
                ["searchfield", "textfield"].contains(command.role), command.visual == nil,
                !source.controls.contains(where: { $0.label == command.label && $0.role == command.role })
            else { return false }
            let candidates = surface.controls.filter { $0.label == command.label && $0.role == command.role }
            return candidates == [command]
        }
    }

    let commands: [SkydiveAffordance]
    let hits: [Hit]
    let sampled: ContinuousClock.Instant
    var inputBounds: [CGRect] = []

    func demonstration(at point: CGPoint, now: ContinuousClock.Instant = .now) -> SkydiveAffordance? {
        guard now >= sampled, now - sampled < .milliseconds(1200) else { return nil }
        let matches = hits.filter { $0.bounds.contains(point) }
        guard matches.count == 1, let command = matches.first?.command,
            hits.lazy.filter({ $0.command == command }).prefix(2).count == 1
        else { return nil }
        return command
    }

    static func shortcut(_ key: String?, flags: Int?) -> String? {
        guard let key, key.count == 1, let flags, (0...15).contains(flags),
            key.unicodeScalars.allSatisfy({ $0.isASCII && (33...126).contains($0.value) })
        else { return nil }
        // AX expresses command inversely. Never infer it from a missing attribute.
        var modifiers = ""
        if flags & 4 != 0 { modifiers += "⌃" }
        if flags & 2 != 0 { modifiers += "⌥" }
        if flags & 1 != 0 { modifiers += "⇧" }
        if flags & 8 == 0 { modifiers += "⌘" }
        return modifiers.isEmpty ? nil : modifiers + key.uppercased()
    }

    static func command(role: String, label: String, region: String, shortcut: String? = nil) -> SkydiveAffordance? {
        let kind = role.replacingOccurrences(of: "_", with: "")
        guard ["button", "checkbox", "radio", "searchfield", "textfield", "tab", "menuitem"].contains(kind),
            kind != "tab" || region == "tabgroup",
            region != "menu" || shortcut != nil,
            label.count <= 32, label.split(separator: " ").count <= 5,
            !label.contains(#/["'<>“”‘’@#=\d:：]|(?i:\b(?:password|profile|account|token)\b|密码|账户|帐号)/#)
        else { return nil }
        return SkydiveAffordance(role: kind, label: label, shortcut: shortcut, region: region)
    }

    /// A bounded, read-only pass. Never open a menu to populate its children.
    @concurrent static func capture(
        _ info: SkydiveFocusContext.Info, browser: Bool, menu: [SkydiveAffordance]?, visual: Bool = false
    ) async -> Self? {
        guard !info.secure, !Task.isCancelled else { return nil }
        let deadline = ContinuousClock.now + .milliseconds(150)
        let reader = SkydiveFocusContext.Reader(app: info, deadline: deadline - .milliseconds(40))
        let app = AXUIElementCreateApplication(info.pid)
        if let window = info.menuWindow {
            guard !browser, info.anchor == nil, info.location == nil else { return nil }
            let commands = menu ?? reader.menuCommands(app)
            let base = SkydiveFocusContext.Info(pid: info.pid, app: info.app, bundle: info.bundle)
            let check = SkydiveFocusContext.Reader(app: base, deadline: deadline)
            guard check.read(includeNearby: false, learning: true)?.menuWindow == window, !Task.isCancelled
            else { return nil }
            return Self(commands: commands, hits: [], sampled: .now)
        }
        guard let anchor = info.anchor, let expected = info.location else { return nil }
        guard let source = reader.surfaceRoot(app: app, anchor: anchor), source.address == expected else { return nil }
        var hits = [Hit]()
        var inputBounds = [CGRect]()
        var seen = Set<SkydiveAffordance>()
        var commands = [SkydiveAffordance]()
        var queue = reader.children(source.root).map { ($0, "") }
        let native = !browser && expected.site == nil
        var index = 0
        while index < min(queue.count, 60), commands.count < 32, !Task.isCancelled, .now < reader.deadline {
            let (node, region) = queue[index]
            index += 1
            guard let role = reader.role(node), !role.hidden else { continue }
            let editable = visual && (role.secure || ["search_field", "text_field", "text_area"].contains(role.kind))
            let fieldBounds = editable ? reader.frameBounds(node) : nil
            // Exclude even fields that have no stable label. If a protected
            // field cannot be located, withhold visual discovery entirely.
            if editable { inputBounds.append(fieldBounds ?? .infinite) }
            guard !role.secure else { continue }
            if role.container || (native && role.kind == "tabgroup") {
                let zone = ["toolbar", "navigation", "tabgroup"].contains(role.kind) ? role.kind : region
                if queue.count < 60 { queue.append(contentsOf: reader.children(node).map { ($0, zone) }) }
                continue
            }
            // Exclude content rows, document text, browser tabs and editable values.
            // Tabs must be native controls with stable identifiers. Field labels
            // come exclusively from AXPlaceholderValue, never AXValue.
            if role.kind == "tab" {
                guard native, region == "tabgroup", reader.hasCommandID(node) else { continue }
            } else {
                guard ["button", "checkbox", "radio", "search_field", "text_field"].contains(role.kind),
                    !region.isEmpty || role.kind == "search_field" || reader.hasCommandID(node)
                else { continue }
            }
            guard
                let label = reader.label(node, role: role),
                let command = command(
                    role: role.kind, label: label,
                    region: region.isEmpty ? (expected.site == nil ? "window" : "webarea") : region)
            else { continue }
            if seen.insert(command).inserted { commands.append(command) }
            if let bounds = fieldBounds ?? reader.frameBounds(node), bounds.width <= 1024, bounds.height <= 360 {
                var hit = Hit(command: command, bounds: bounds)
                if ["searchfield", "textfield"].contains(command.role) {
                    hit.field = .init(window: anchor.window, field: node)
                }
                hits.append(hit)
            }
        }
        // Browser menus belong to the host, never to the site.
        if expected.site == nil {
            let items = menu ?? reader.menuCommands(app)
            commands.append(contentsOf: items.prefix(48 - commands.count))
        }
        let check = SkydiveFocusContext.Reader(app: info, deadline: deadline)
        guard check.surfaceRoot(app: app, anchor: anchor)?.address == expected, !Task.isCancelled else { return nil }
        return Self(commands: commands, hits: hits, sampled: .now, inputBounds: inputBounds)
    }
}

extension SkydiveFocusContext.Reader {
    func surfaceRoot(app: AXUIElement, anchor: SkydiveFocusContext.Anchor)
        -> (address: SkydiveLocation, root: AXUIElement)?
    {
        guard let values = attributes(app, [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute]),
            let window = element(values[0]), CFEqual(window, anchor.window),
            let field = SkydiveFocusContext.focusedElement(in: app, batched: values[1]), CFEqual(field, anchor.field),
            let role = role(field), !role.secure
        else { return nil }
        let metadata = attributes(window, [kAXTitleAttribute, kAXDocumentAttribute] + Self.locationFields)
        return location(window: window, focused: field, metadata: metadata)
    }

    fileprivate func hasCommandID(_ node: AXUIElement) -> Bool {
        guard let value = attributes(node, [kAXIdentifierAttribute])?[0] as? String else { return false }
        return value.wholeMatch(of: #/[A-Za-z_][A-Za-z_.-]{1,63}/#) != nil
    }

    func hasCharacters(_ node: AXUIElement) -> Bool? {
        guard let count = attributes(node, [kAXNumberOfCharactersAttribute])?.first as? Int, count >= 0
        else { return nil }
        return count > 0
    }

    func frameBounds(_ node: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let values = attributes(node, [kAXPositionAttribute, kAXSizeAttribute]),
            CFGetTypeID(values[0]) == AXValueGetTypeID(), CFGetTypeID(values[1]) == AXValueGetTypeID(),
            AXValueGetValue(values[0] as! AXValue, .cgPoint, &origin),
            AXValueGetValue(values[1] as! AXValue, .cgSize, &size),
            origin.x.isFinite, origin.y.isFinite, size.width.isFinite, size.height.isFinite,
            size.width >= 1, size.height >= 1
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    fileprivate func menuCommands(_ app: AXUIElement) -> [SkydiveAffordance] {
        guard let item = attributes(app, [kAXMenuBarAttribute])?.first, let bar = element(item) else { return [] }
        var commands = [SkydiveAffordance]()
        let fields = [kAXTitleAttribute, kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, "AXHidden"]
        // The first menu belongs to macOS. Even its shortcut labels can contain
        // the signed-in user's name. Skip it before reading any commands.
        for top in children(bar, limit: 12).dropFirst() {
            guard .now < deadline, !Task.isCancelled, commands.count < 32 else { break }
            guard let menu = children(top, limit: 1).first else { continue }
            for command in children(menu, limit: 22) {
                guard .now < deadline, !Task.isCancelled, commands.count < 32 else { break }
                guard let values = attributes(command, fields), values[3] as? Bool != true,
                    let key = SkydiveSurfaceInventory.shortcut(values[1] as? String, flags: values[2] as? Int),
                    let label = SkydiveFocusContext.Info.brief(values[0] as? String),
                    let item = SkydiveSurfaceInventory.command(
                        role: "menuitem", label: label, region: "menu", shortcut: key)
                else { continue }
                commands.append(item)
            }
        }
        return commands
    }
}
