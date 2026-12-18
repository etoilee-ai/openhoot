import Foundation

/// A short, untrusted description of one foreground surface. It never grants control authority.
package struct SkydiveScreenContext: Codable, Sendable, Equatable {
    package let id: UUID
    package let app: String
    package let bundle: String?
    package let appVersion: String?
    package let title: String?
    package let focus: String?
    package let controls: [String]
    /// Optional on older peers. Each role corresponds to one nearby label.
    package let controlRoles: [String]?
    /// Local learning metadata, independent of the labels shown to the planner.
    package let knowledge: SkydiveSurfaceInfo?

    package var withoutLearning: Self {
        guard knowledge != nil else { return self }
        return Self(
            id: id, app: app, bundle: bundle, title: title, focus: focus, controls: controls,
            controlRoles: controlRoles, appVersion: appVersion)
    }

    /// Late menu and visual discovery can enrich the same view while a control read
    /// is in flight. Never treat a replacement, removal or new native target as enrichment.
    package func preservesPreparedTargets(from previous: Self?) -> Bool {
        guard let previous else { return false }
        if self == previous { return true }
        guard id == previous.id, app == previous.app, bundle == previous.bundle, appVersion == previous.appVersion,
            title == previous.title, focus == previous.focus, controls == previous.controls,
            controlRoles == previous.controlRoles, let old = previous.knowledge, let new = knowledge,
            let window = old.windowID, window == new.windowID, old.scope == new.scope,
            old.name == new.name, old.kind == new.kind, old.page == new.page, old.revision == new.revision,
            !old.transient, !new.transient, old.demonstration == nil, new.demonstration == nil,
            old.edited == nil, new.edited == nil, new.controls.count > old.controls.count, old.valid, new.valid
        else { return false }
        // Visual labels can arrive before the menu tail. Preserve the order and
        // full identity of all previous entries, including shortcuts and visual cues.
        var remaining = old.controls[...]
        var labels = Set(controls).union(old.controls.map(\.label))
        for item in new.controls {
            if item == remaining.first {
                remaining.removeFirst()
                continue
            }
            let menu = item.region == "menu" && item.role == "menuitem" && item.shortcut != nil
            let visual = item.region == "visual" && item.role == "button" && item.visual != nil && item.shortcut == nil
            guard menu || visual, labels.insert(item.label).inserted else { return false }
        }
        return remaining.isEmpty
    }

    package init(
        id: UUID, app: String, bundle: String? = nil, title: String? = nil, focus: String? = nil,
        controls: [String] = [], controlRoles: [String]? = nil, appVersion: String? = nil,
        knowledge: SkydiveSurfaceInfo? = nil
    ) {
        self.id = id
        self.app = String(app.prefix(72))
        self.bundle = bundle.map { String($0.prefix(128)) }
        self.appVersion = appVersion.flatMap { (1...64).contains($0.utf8.count) ? $0 : nil }
        self.title = title.map { String($0.prefix(96)) }
        self.focus = focus.map { String($0.prefix(96)) }
        self.knowledge = knowledge
        self.controls = controls.prefix(10).map { String($0.prefix(48)) }
        self.controlRoles = controlRoles.flatMap { roles in
            roles.count == controls.count ? Array(roles.prefix(10)) : nil
        }
    }
}
