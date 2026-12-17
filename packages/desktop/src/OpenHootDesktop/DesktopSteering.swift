import AppKit
import Carbon.HIToolbox
import OpenHootConnectorContracts
import ScreenCaptureKit

/// Compared locally before each arrow. Never send a document address as telemetry.
struct SteeringTarget: Equatable, Sendable {
    static let surfaceRoles: Set<String> = ["AXWebArea", "AXGroup", "AXCanvas", "AXImage", "AXGenericContainer"]
    // A browser can focus a plain push button while arrows still bubble to the page.
    // Never expand the set of key codes or treat a stateful control as a surface.
    static func allowsButton(
        _ element: AppElement?, subrole: String?, hasPopup: Bool, expanded: Bool, hasValue: Bool
    ) -> Bool {
        guard subrole == nil, !hasPopup, !expanded, !hasValue,
            let element, element.kind == "button", element.label?.isEmpty == false,
            element.states.allSatisfy({ $0 == "focused" }), element.menu == nil
        else { return false }
        return !DesktopComputerUse.irreversible(element)
    }

    let window: String
    let focus: String
    let document: String
    let address: String
}

/// The connector validates the exact command as well as the model-facing schema.
struct DirectionalInput: Sendable {
    let arrow: KeyChord

    init(_ direction: String) throws {
        switch direction {
        case "U": arrow = try KeyChord("up")
        case "D": arrow = try KeyChord("down")
        case "L": arrow = try KeyChord("left")
        case "R": arrow = try KeyChord("right")
        default: throw LocalToolError("Choose exactly one direction: L, R, U or D.")
        }
    }
}

extension DesktopComputerUse {
    func steer(
        _ view: DesktopView, args: LocalToolArguments, check: LocalAccessCheck, feedbackAccess: LocalAccessCheck
    ) async throws -> LocalToolOutput {
        let input = try DirectionalInput(args.text("direction"))
        guard view.steeringRegion == nil || args.strings["region"] == nil else { throw DesktopView.stale }
        let region = try args.strings["region"].map(SteeringRegion.init) ?? view.steeringRegion
        let app = view.app
        try view.validate(id: args.text("view"), ticket: control.ticket())
        try view.input.check(requireStillPointer: false)
        try check()
        guard await RunningApps.isFrontmost(app.pid), !IsSecureEventInputEnabled() else { throw DesktopView.stale }
        let target = try await elements.run { try $0.steeringTarget(view) }
        guard WindowPictures.allowed, WindowPictures.frontWindow(of: app.pid, focusedFrame: view.frame) == view.window,
            view.steering == nil || view.steering == target
        else { throw DesktopView.stale }

        await presence?.act(in: app.name)
        let start = ContinuousClock.now
        let capture = try await VoiceWindowVideo.open(view, through: presence)
        let movie = capture.movie
        var retained = false
        defer {
            if !retained { Task { @MainActor in capture.stop() } }
        }
        var posted = false
        let observation: WindowMotion.Observation
        let pressed: WindowMotion.Post
        do {
            try await movie.waitForFrame(check: check)
            guard (try? await elements.run({ try $0.steeringTarget(view) })) == target else {
                VoiceDiagnostics.record("focus_before_key", tool: "steer")
                throw DesktopView.stale
            }
            let action: (WindowMotion.Frame, WindowMotion.Post)? = try await MainActor.run { [presence] in
                guard RunningApps.isFrontmost(app.pid),
                    WindowPictures.frontWindow(of: app.pid, focusedFrame: view.frame) == view.window
                else {
                    VoiceDiagnostics.record("window_before_key", tool: "steer")
                    throw DesktopView.stale
                }
                guard WindowPictures.allowed, !IsSecureEventInputEnabled(),
                    CGEventSource.flagsState(.combinedSessionState)
                        .intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
                else {
                    VoiceDiagnostics.record("input_blocked_before_key", tool: "steer")
                    throw DesktopView.stale
                }
                try check()
                guard let frame = try movie.inputFrame(view, region: region) else { return nil }
                try check()
                presence?.postingInput()
                input.arrow.post()
                let posted = WindowMotion.Post()
                presence?.postedInput()
                return (frame, posted)
            }
            guard let (before, time) = action else {
                let picture = try await movie.refresh(view, region: region, check: check)
                try check()
                guard try await elements.run({ try $0.steeringTarget(view) }) == target,
                    await RunningApps.isFrontmost(app.pid),
                    WindowPictures.frontWindow(of: app.pid, focusedFrame: view.frame) == view.window,
                    WindowPictures.allowed, !IsSecureEventInputEnabled()
                else { throw DesktopView.stale }
                try check()
                let requested = beginView()
                _ = remember(
                    picture, app: app, title: view.title, ticket: view.ticket, requested: requested, liveSample: true)
                latestView?.steering = target
                guard let fresh = latestView else { throw DesktopView.stale }
                retained = await presence?.video.keep(capture, after: view.id, for: fresh, control: control) == true
                return .init(
                    data: Data("The surface changed. No key sent. Reconsider the fresh picture.".utf8),
                    pictures: [LocalToolPicture(data: picture.jpeg, mimeType: "image/jpeg", view: fresh.binding)],
                    outcome: .refreshed)
            }
            pressed = time
            posted = true
            VoiceDiagnostics.record("arrow", since: start, tool: "steer", count: 1)
            let userInput = ActInput()
            observation = try await movie.after(view, region: region, before: before, posted: pressed) {
                try feedbackAccess()
                try userInput.check(requireStillPointer: false)
            }
            try userInput.check(requireStillPointer: false)
            try feedbackAccess()
        } catch {
            try Task.checkCancellation()
            VoiceDiagnostics.record(
                posted ? "interrupted_after_key" : "interrupted_before_key", tool: "steer",
                count: (error as? ActInterruption)?.userInput == true ? 1 : 0)
            let note =
                posted
                ? "One arrow was sent. Check its effect before deciding again."
                : "No arrow was sent. The view changed before input."
            return .init(
                data: Data(note.utf8),
                outcome: (error as? ActInterruption)?.userInput == true ? .userInput : .interrupted)
        }
        try Task.checkCancellation()
        guard (try? feedbackAccess()) != nil, await RunningApps.isFrontmost(app.pid),
            WindowPictures.allowed, !IsSecureEventInputEnabled(),
            WindowPictures.frontWindow(of: app.pid, focusedFrame: view.frame) == view.window
        else {
            VoiceDiagnostics.record("window_after_key", tool: "steer")
            return .init(data: Data("One arrow sent. Inspect the foreground window.".utf8), outcome: .interrupted)
        }
        guard let current = try? await elements.run({ try $0.steeringTarget(view) }),
            current.window == target.window, current.document == target.document, current.address == target.address
        else {
            VoiceDiagnostics.record("target_changed_after_key", tool: "steer")
            return .init(data: Data("One arrow sent. Recheck the new focus.".utf8), outcome: .interrupted)
        }
        let picture = observation.picture
        VoiceDiagnostics.record(
            observation.changed ? "frame_changed" : "frame_still", since: pressed.at,
            tool: "steer", count: observation.samples, bytes: picture.jpeg.count)
        // A control can hand focus back to the page when a result appears.
        // Show that result, but issue no further input ticket until a new inspection.
        guard current.focus == target.focus else {
            return .init(
                data: Data("One arrow sent. Focus changed within the page. Inspect before further input.".utf8),
                pictures: [LocalToolPicture(data: picture.jpeg, mimeType: "image/jpeg")])
        }
        let requested = beginView()
        _ = remember(
            picture, app: app, title: view.title, ticket: view.ticket, requested: requested, liveSample: true)
        latestView?.steering = target
        latestView?.steeringRegion = region
        guard let fresh = latestView else { throw DesktopView.stale }
        retained = await presence?.video.keep(capture, after: view.id, for: fresh, control: control) == true
        let binding = LocalToolPicture.View(
            id: fresh.id, app: fresh.binding.app, window: view.window, changed: observation.changed)
        let note =
            observation.changed
            ? "One arrow sent. Evaluate the latest image."
            : "One arrow sent. No visible change. Choose a different move or inspect."
        return .init(
            data: Data(note.utf8),
            pictures: [LocalToolPicture(data: picture.jpeg, mimeType: "image/jpeg", view: binding)])
    }
}
