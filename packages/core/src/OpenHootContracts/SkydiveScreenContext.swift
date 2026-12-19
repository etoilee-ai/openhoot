import Foundation

/// A short, untrusted description of one foreground surface. It never grants control authority.
package struct SkydiveScreenContext: Codable, Sendable, Equatable {
    package let id: UUID
    package let app: String
    package let bundle: String?
    package let appVersion: String?
    /// Signed app metadata, independent of site identity and local learning.
    package let isBrowser: Bool?
    /// Ephemeral visible page controls. Never include a URL, field value or raw markup.
    package let webControls: String?
    /// Local diagnostics only. No provider input or persisted content comes from this field.
    package let webStatus: String?

    /// A bounded view for read-only lanes. Keep actionable IDs on the main lane.
    package var webHints: String? {
        guard isBrowser == true, let webControls, webControls.utf8.count <= 6144, focus != nil else { return nil }
        var lines = [Substring]()
        var remaining = 1200
        for row in webControls.split(separator: "\n") {
            let hint = row.hasPrefix("@web") ? row.drop(while: { $0 != " " }).dropFirst() : row
            guard !hint.isEmpty, !hint.contains("@web"), hint.utf8.count < remaining else { continue }
            remaining -= hint.utf8.count + 1
            lines.append(hint)
            if lines.count == 12 { break }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
    package let title: String?
    package let focus: String?
    package let controls: [String]
    /// Optional on older peers. Each role corresponds to one nearby label.
    package let controlRoles: [String]?
    /// Integer desktop point strings aligned with controls. Nil marks an
    /// ambiguous, obscured or unmeasured center. Never persist these hints.
    package let controlCenters: [String?]?
    /// Local stream change, in screen points. A change is not proof of success.
    package struct Change: Codable, Sendable, Equatable {
        package let id: UUID
        package let x: Int32
        package let y: Int32
        package let width: Int32
        package let height: Int32

        /// Percentage of unmasked tiles that changed, independent of their bounding box.
        package let changedPercent: Int?
        /// Capture time of the newer frame, on the same clock as SkydiveActionPreview.
        /// Older peers can report a change without dating it.
        package let capturedUptimeMS: Int?
        /// The live crop still aligns with this published preview. Steering only.
        package let motionSinceFrameID: String?

        package init?(
            bounds: CGRect, changedPercent: Int? = nil, capturedUptimeMS: Int? = nil, motionSinceFrameID: String? = nil
        ) {
            self.changedPercent = changedPercent
            self.capturedUptimeMS = capturedUptimeMS
            self.motionSinceFrameID = motionSinceFrameID
            guard let x = Int32(exactly: bounds.origin.x), let y = Int32(exactly: bounds.origin.y),
                let width = Int32(exactly: bounds.size.width), let height = Int32(exactly: bounds.size.height)
            else { return nil }
            id = UUID()
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            guard valid else { return nil }
        }

        package init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(UUID.self, forKey: .id)
            x = try values.decode(Int32.self, forKey: .x)
            y = try values.decode(Int32.self, forKey: .y)
            width = try values.decode(Int32.self, forKey: .width)
            height = try values.decode(Int32.self, forKey: .height)
            changedPercent = try values.decodeIfPresent(Int.self, forKey: .changedPercent)
            capturedUptimeMS = try values.decodeIfPresent(Int.self, forKey: .capturedUptimeMS)
            motionSinceFrameID = try values.decodeIfPresent(String.self, forKey: .motionSinceFrameID)
            guard valid else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "Invalid screen change."))
            }
        }

        private var valid: Bool {
            guard width > 0, height > 0, (0...100).contains(changedPercent ?? 0) else { return false }
            if let motionSinceFrameID {
                guard changedPercent != nil, capturedUptimeMS != nil, SkydiveActionPreview.validID(motionSinceFrameID)
                else { return false }
            }
            guard let capturedUptimeMS else { return true }
            return (0...Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)).contains(capturedUptimeMS)
        }
    }
    package let change: Change?
    /// Local learning metadata, independent of the labels shown to the planner.
    package let knowledge: SkydiveSurfaceInfo?

    package var withoutLearning: Self {
        guard knowledge != nil else { return self }
        return Self(
            id: id, app: app, bundle: bundle, title: title, focus: focus, controls: controls,
            controlRoles: controlRoles, controlCenters: controlCenters, change: change, appVersion: appVersion,
            isBrowser: isBrowser, webControls: webControls, webStatus: webStatus)
    }

    /// A pixel delta supersedes visual evidence independently of AX controls.
    /// Late menu and visual discovery can enrich the same view while a control read
    /// is in flight. Never treat a replacement, removal or new native target as enrichment.
    package func preservesPreparedTargets(from previous: Self?) -> Bool {
        guard let previous else { return false }
        guard id == previous.id, app == previous.app, bundle == previous.bundle, appVersion == previous.appVersion,
            title == previous.title, focus == previous.focus, controls == previous.controls,
            controlRoles == previous.controlRoles, controlCenters == previous.controlCenters,
            webControls == previous.webControls
        else { return false }
        if knowledge == previous.knowledge { return true }
        guard let old = previous.knowledge, let new = knowledge,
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
        controls: [String] = [], controlRoles: [String]? = nil, controlCenters: [String?]? = nil, change: Change? = nil,
        appVersion: String? = nil, isBrowser: Bool? = nil, webControls: String? = nil, webStatus: String? = nil,
        knowledge: SkydiveSurfaceInfo? = nil
    ) {
        self.id = id
        self.app = String(app.prefix(72))
        self.bundle = bundle.map { String($0.prefix(128)) }
        self.isBrowser = isBrowser
        self.webControls = isBrowser == true && (webControls?.utf8.count ?? 0) <= 6144 ? webControls : nil
        self.webStatus = isBrowser == true ? webStatus : nil
        self.appVersion = appVersion.flatMap { (1...64).contains($0.utf8.count) ? $0 : nil }
        self.title = title.map { String($0.prefix(96)) }
        self.focus = focus.map { String($0.prefix(96)) }
        self.knowledge = knowledge
        self.change = change
        self.controls = controls.prefix(10).map { String($0.prefix(48)) }
        self.controlCenters = controlCenters.flatMap { points in
            guard points.count == controls.count, points.contains(where: { $0 != nil }),
                points.compactMap({ $0 }).allSatisfy({ $0.wholeMatch(of: #/-?[0-9]{1,7},-?[0-9]{1,7}/#) != nil })
            else { return nil }
            return Array(points.prefix(10))
        }
        self.controlRoles = controlRoles.flatMap { roles in
            roles.count == controls.count ? Array(roles.prefix(10)) : nil
        }
    }
}
