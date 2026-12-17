import Foundation
import ImageIO
import OpenHootConnectorContracts

/// Only negative evidence. This history cannot authorize an action. It is
/// owned by one spoken instruction and never stores typed text or key values.
struct VoiceActionProgress {
    enum Target: Equatable {
        case control(String)
        case mouse(CGPoint)
        case keyboard

        /// A recovery capture can be 1600 pixels wide after a 1024 pixel
        /// feedback image. Compare the same location in window fractions.
        static func point(x: Int, y: Int, in image: Data) -> Self? {
            guard let source = CGImageSourceCreateWithData(image as CFData, nil),
                let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let width = props[kCGImagePropertyPixelWidth] as? Int, (0..<width).contains(x),
                let height = props[kCGImagePropertyPixelHeight] as? Int, (0..<height).contains(y)
            else { return nil }
            return .mouse(CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(width), y: (CGFloat(y) + 0.5) / CGFloat(height)))
        }

        func matches(_ other: Self) -> Bool {
            if case .mouse(let a) = self, case .mouse(let b) = other {
                return abs(a.x - b.x) <= 0.007 && abs(a.y - b.y) <= 0.01
            }
            return self == other
        }

        var mouseTarget: Bool {
            if case .mouse = self { return true }
            return false
        }

        var controlTarget: Bool {
            if case .control = self { return true }
            return false
        }

        var region: SteeringRegion? {
            guard case .mouse(let point) = self else { return nil }
            let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
            return SteeringRegion(
                control: CGRect(x: point.x - 0.025, y: point.y - 0.04, width: 0.05, height: 0.08), in: bounds)
        }
    }

    private var controlsOnly: VoiceControlReceipt.Window?
    private var evidence: LocalToolPicture?
    private var page: VoiceBrowserWindow?
    private var failed: [Target] = []
    private var redirected = false
    var isEmpty: Bool { failed.isEmpty }

    var advice: String {
        guard !failed.isEmpty else { return "" }
        var notes: [String] = []
        if failed.contains(.keyboard) {
            notes.append("Keyboard focus was unavailable. No input was sent. Establish the correct focus first.")
        }
        if failed.contains(where: \.controlTarget) {
            notes.append(
                "The previous AX control had no confirmed effect. Treat a renumbered copy as the same control.")
        }
        if failed.contains(where: \.mouseTarget) {
            notes.append("A mouse target already failed on this view. Do not click the same spot.")
        }
        return notes.joined(separator: " ")
            + " Use the latest picture to choose a different approach. Do not restart or repeat uncertain actions.\n"
    }

    /// Preserve failures across read-only inspections and keyboard errors.
    /// The screenshot alone never authorizes dropping a focus or input check.
    mutating func reconcile(_ picture: LocalToolPicture, browser: VoiceBrowserWindow?) async {
        if controlsOnly != nil {
            self = Self()
            return
        }
        guard let evidence else { return }
        guard let view = picture.view, view.window != nil, view.window == evidence.view?.window,
            view.app == evidence.view?.app, browser == page
        else {
            self = Self()
            return
        }
        if picture.data == evidence.data { return }
        let area = failed.compactMap(\.region).last
        if (try? await VoiceFrame.unchanged(evidence, picture, region: area)) != true { self = Self() }
    }

    mutating func reconcileControls(in window: VoiceControlReceipt.Window) {
        if controlsOnly != window { self = Self() }
    }

    mutating func record(
        _ target: Target, picture: LocalToolPicture?, browser: VoiceBrowserWindow?,
        controls: VoiceControlReceipt.Window? = nil
    ) {
        guard picture?.view?.window != nil || (controls != nil && target.controlTarget) else { return }
        controlsOnly = controls
        evidence = picture
        page = browser
        if !contains(target) {
            failed.append(target)
            // Bounded local history, no limit on the number of steps.
            if failed.count > 8 { failed.removeFirst() }
        }
    }

    func contains(_ target: Target) -> Bool { failed.contains { $0.matches(target) } }

    /// Only clarify after returning a fresh picture and a chance to replan.
    mutating func redirect() -> Bool {
        defer { redirected = true }
        return redirected
    }
}
