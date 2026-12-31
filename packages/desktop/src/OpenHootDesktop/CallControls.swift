import ApplicationServices
import OpenHootInterface

/// Read only roles and control identifiers from the candidate app. No titles, values,
/// descriptions, focus changes, enhanced accessibility requests or input monitoring.
enum CallControls {
    private static let slack = "com.tinyspeck.slackmacgap"
    private static let teams = ["com.microsoft.teams", "com.microsoft.teams2"]

    static func match(_ id: String, owner: String) -> CallSnapshot.Control? {
        if owner == "us.zoom.xos" {
            switch id {
            case "leave", "MeetingTopBarInfoButton", "ZMMTToolbarContentIdentifierLeave",
                "zm.meeting.leavemeeting.leaveMeetingButton",
                "zm.meeting.leavemeeting.endMeetingButton", "zm.meeting.leavemeeting.returnMainButton":
                return .live
            default: return nil
            }
        }
        if owner == slack {
            switch id {
            case "huddle_leave_button", "huddle-leave-button", "huddle_peer_tile": return .live
            case "huddle_start_button", "huddle-start-button": return .waiting
            default: return nil
            }
        }
        if teams.contains(owner) || CallSnapshot.browsers.contains(owner) {
            switch id {
            case "hangup-button", "call-duration-custom", "leave-call-button", "roster-button": return .live
            case "prejoin-join-button": return .waiting
            default: break
            }
        }
        return nil
    }

    struct Hints {
        let owner: String
        private var audio = false
        private var video = false
        private(set) var result: CallSnapshot.Control?

        init(owner: String) { self.owner = owner }

        mutating func check(_ id: String) {
            guard result != .live else { return }
            if owner == "us.zoom.xos" {
                audio = audio || id == "Audio"
                video = video || id == "Video"
                if audio && video { result = .waiting }
            }
            if let match = CallControls.match(id, owner: owner) { result = match }
        }
    }

    static func read(owner: String, pid: pid_t, until deadline: ContinuousClock.Instant) -> CallSnapshot.Control? {
        let browser = CallSnapshot.browsers.contains(owner)
        guard browser || teams.contains(owner) || owner == slack || owner == "us.zoom.xos",
            AXIsProcessTrusted()
        else { return nil }
        let app = AXUIElementCreateApplication(pid)
        func children(_ node: AXUIElement, _ attribute: String, limit: Int) -> [AXUIElement] {
            var result: CFArray?
            guard ContinuousClock.now < deadline, AXUIElementSetMessagingTimeout(node, 0.02) == .success,
                AXUIElementCopyAttributeValues(node, attribute as CFString, 0, limit, &result) == .success
            else { return [] }
            return result as? [AXUIElement] ?? []
        }
        var nodes = children(app, kAXWindowsAttribute, limit: 4)
        var index = 0
        var hints = Hints(owner: owner)
        var names = [kAXRoleAttribute, kAXIdentifierAttribute, "AXDOMIdentifier"]
        if owner == slack { names.append("AXDOMClassList") }
        while index < nodes.count, index < 80, ContinuousClock.now < deadline {
            let node = nodes[index]
            index += 1
            guard let attributes = node.attributeValues(names, timeout: 0.02),
                let role = attributes.first as? String
            else { continue }
            if [kAXButtonRole, kAXCheckBoxRole, kAXToolbarRole, kAXGroupRole, kAXStaticTextRole].contains(role) {
                if owner == slack, let classes = attributes.last as? [String], classes.contains("huddle_peer_tile") {
                    return .live
                }
                for case let id as String in attributes.dropFirst() {
                    hints.check(id)
                    if hints.result == .live { return .live }
                }
            }
            // Never descend into browser pages, tab lists, text areas or chat histories.
            if [kAXWindowRole, kAXSheetRole, kAXToolbarRole, kAXGroupRole, kAXSplitGroupRole].contains(role)
                || (!browser && role == "AXWebArea")
            {
                nodes += children(node, kAXChildrenAttribute, limit: 16)
            }
        }
        return hints.result
    }
}
