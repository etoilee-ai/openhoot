import AppKit
import Carbon.HIToolbox
import OpenHootConnectorContracts

struct BlankTab: Equatable, Sendable {
    let window: String
    let frame: CGRect
    let document: String

    static let empty: Set<String> = ["about:blank", "chrome://newtab/", "chrome://new-tab-page/"]
    static let unavailable = LocalToolError(
        "A verified, empty Chrome tab and its address bar are required. Inspect the current window.")

    func accepts(_ value: String) -> Bool {
        value == document || (document != "about:blank" && value.isEmpty)
    }

    /// No path, URL scheme, port, search string, address literal or local suffix.
    static func homepage(_ host: String) throws -> String {
        let parts = host.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard (4...253).contains(host.utf8.count), host.utf8.allSatisfy({ $0 < 128 }),
            parts.count >= 2, let suffix = parts.last, suffix.count >= 2,
            suffix.allSatisfy({ $0.isLetter }),
            !["localhost", "local", "localdomain", "internal", "lan", "home", "invalid", "onion", "arpa"].contains(
                suffix),
            parts.allSatisfy({ part in
                (1...63).contains(part.count) && part.first != "-" && part.last != "-"
                    && part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
            })
        else { throw LocalToolError("Provide just the website hostname. No address was entered.") }
        return "https://" + host.lowercased() + "/"
    }
}

/// A voice request for a blank tab is tied to the window where listening
/// began. Keep identifiers local. Window titles cannot identify a tab.
struct VoiceBrowserWindow: Equatable, Sendable {
    let pid: pid_t
    let id: CGWindowID
    let document: String

    var isBlank: Bool { BlankTab.empty.contains(document) }

    @MainActor struct Monitor {
        let read: @MainActor () async -> VoiceBrowserWindow?
        let exists: @MainActor (VoiceBrowserWindow) -> Bool
        static let live = Self(read: { await VoiceBrowserWindow.current() }, exists: { $0.exists })
    }

    @MainActor static func current() async -> Self? {
        guard AXIsProcessTrusted(), WindowPictures.allowed, !IsSecureEventInputEnabled(),
            let app = try? RunningApps.resolve(nil), app.bundleID == "com.google.Chrome",
            let (frame, document) = try? await AppElements().run({ try $0.browserWindow(app) }),
            RunningApps.isFrontmost(app.pid),
            let id = WindowPictures.frontWindow(of: app.pid, focusedFrame: frame)
        else { return nil }
        return Self(pid: app.pid, id: id, document: document)
    }

    @MainActor var exists: Bool { Self.windowExists(pid: pid, id: id) }

    @MainActor static func windowExists(pid: pid_t, id: CGWindowID) -> Bool {
        guard let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]] else {
            return false
        }
        return rows.contains {
            ($0[kCGWindowNumber as String] as? CGWindowID) == id
                && ($0[kCGWindowOwnerPID as String] as? pid_t) == pid
        }
    }
}

extension DesktopComputerUse {
    /// One address-bar operation. Do not open arbitrary links with Launch Services,
    /// switch applications, replace a loaded tab or submit an unverified field.
    func visitHomepage(_ args: LocalToolArguments, check: LocalAccessCheck, access: LocalAccessCheck) async throws
        -> LocalToolOutput
    {
        let address = try BlankTab.homepage(args.text("host"))
        let app = try await RunningApps.resolve(nil)
        guard app.bundleID == "com.google.Chrome", await RunningApps.isFrontmost(app.pid), !IsSecureEventInputEnabled()
        else { throw BlankTab.unavailable }
        let tab = try await elements.run { try $0.blankTab(app) }
        guard let window = WindowPictures.frontWindow(of: app.pid, focusedFrame: tab.frame) else {
            throw BlankTab.unavailable
        }
        await presence?.act(in: app.name)
        let location = try KeyChord("cmd+l")
        let submit = try KeyChord("return")
        @MainActor func post(_ chord: KeyChord, presence: ComputerUsePresence?) throws {
            guard RunningApps.isFrontmost(app.pid), !IsSecureEventInputEnabled(),
                WindowPictures.frontWindow(of: app.pid, focusedFrame: tab.frame) == window,
                CGEventSource.flagsState(.combinedSessionState)
                    .intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
            else { throw BlankTab.unavailable }
            try check()
            presence?.postingInput()
            chord.post()
            presence?.postedInput()
        }
        try await post(location, presence: presence)
        try await Task.sleep(for: .milliseconds(90))
        try check()
        guard await RunningApps.isFrontmost(app.pid), !IsSecureEventInputEnabled() else { throw BlankTab.unavailable }
        let field = try await elements.run {
            try $0.setAddress(address, app: app, tab: tab, check: check)
        }
        try await Task.sleep(for: .milliseconds(65))
        try check()
        try await elements.run { try $0.verifyAddress(address, app: app, tab: tab, field: field, key: submit) }
        try await post(submit, presence: presence)
        VoiceDiagnostics.record("address_submitted", tool: "visit_homepage")

        // Return the acknowledgement immediately. A later speech checkpoint or
        // the final turn can inspect the arriving page without blocking on load.
        if VoiceInputFence.draftApp != nil {
            return .init(data: Data("Address submitted. Verify the destination on the next observation.".utf8))
        }

        // The address was submitted. A slow load is never grounds for sending it again.
        let deadline = ContinuousClock.now + .seconds(4)
        do {
            repeat {
                try await Task.sleep(for: .milliseconds(90))
                try check()
                guard await RunningApps.isFrontmost(app.pid), !IsSecureEventInputEnabled() else {
                    throw DesktopView.stale
                }
                if try await elements.run({ try $0.pageArrived(app, tab: tab) }) {
                    break
                }
            } while .now < deadline
            try check()
            guard WindowPictures.frontWindow(of: app.pid, focusedFrame: tab.frame) == window else {
                throw DesktopView.stale
            }
        } catch {
            try Task.checkCancellation()
            return .init(
                data: Data("Address submitted. Reinspect before proceeding.".utf8),
                outcome: (error as? ActInterruption)?.userInput == true ? .userInput : .interrupted)
        }
        return await feedback(
            after: "Address submitted in the blank tab. Check the page. Inspect if loading.",
            in: app, liveSample: true, access: access)
    }
}
