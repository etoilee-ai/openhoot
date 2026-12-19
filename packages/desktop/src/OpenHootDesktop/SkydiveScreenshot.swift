import AppKit
import Carbon.HIToolbox
import ImageIO
import OpenHootContracts
import OpenHootInterface
import UniformTypeIdentifiers

/// A capture or a scoped action receipt can supply fresh, window-bound text and points.
@MainActor
final class SkydiveScreenshot {
    typealias Call = @MainActor (String, Data) async throws -> Data
    /// Scoped to one explicit foreground read. The callbacks never outlive
    /// perform(), so a later call cannot consume another screenshot's geometry.
    struct LiveRead {
        enum Sample {
            case document(SkydiveWorkspaceImage.Preview)
            case localText(SkydiveLiveFrames.Frame, prepared: SkydiveWindowText? = nil)
        }
        let window: SkydiveLiveFrames.Window
        let current: @MainActor () -> Bool
        let read: @MainActor () async -> Sample?
        let deliver: @MainActor (SkydiveWorkspaceImage.Preview) -> Bool
        /// Only set when the caller has uniquely matched the foreground application.
        var app: String?
    }
    private var attempt: UUID?
    private let front: @MainActor () -> pid_t?
    private let allowed: @MainActor () -> Bool
    private let accessible: @MainActor () -> Bool
    private let binding: @MainActor (pid_t) async -> SkydiveFocus?
    typealias AreaLookup = @MainActor (SkydiveLiveFrames.Window) async -> SkydiveWorkspaceImage.Area?
    private let area: AreaLookup
    typealias ReadText = @MainActor (SkydiveLiveFrames.Frame) async throws -> SkydiveWindowText
    private let readText: ReadText
    private let frontWindow: @MainActor () -> SkydiveLiveFrames.Window?
    private var evidence: SkydiveScreenshotEvidence?
    var observedPoints: SkydiveObservedPoints? { evidence?.targets }
    private var invalidatedAt: ContinuousClock.Instant?
    private var windowCapture = false
    var previewSource: SkydiveLiveFrames.Window? {
        guard windowCapture, let targets = evidence?.targets, targets.fresh(in: frontWindow()) else { return nil }
        return targets.window
    }
    private var occlusion: (front: SkydiveLiveFrames.Window, text: String, expires: ContinuousClock.Instant)?
    private var retired = SkydiveObservedPoints.Retired()

    init(
        front: @escaping @MainActor () -> pid_t? = {
            guard !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication,
                !app.isTerminated, app.isActive
            else { return nil }
            return app.processIdentifier
        },
        allowed: @escaping @MainActor () -> Bool = { WindowPictures.allowed },
        accessible: @escaping @MainActor () -> Bool = { AXIsProcessTrusted() },
        binding: @escaping @MainActor (pid_t) async -> SkydiveFocus? = SkydiveScreenshot.bindFocus,
        frontWindow: @escaping @MainActor () -> SkydiveLiveFrames.Window? = SkydiveLiveFrames.front,
        area: @escaping AreaLookup = { await SkydiveWorkspaceImage.area(in: $0) },
        readText: @escaping ReadText = { try await SkydiveWindowText.read($0, hints: []) }
    ) {
        self.front = front
        self.allowed = allowed
        self.accessible = accessible
        self.binding = binding
        self.frontWindow = frontWindow
        self.area = area
        self.readText = readText
    }

    /// A display capture can start on a desktop without a focused window.
    private static func bindFocus(_ pid: pid_t) async -> SkydiveFocus? {
        guard AXIsProcessTrusted() else { return nil }
        let focus = SkydiveFocus(pid: pid)
        do {
            try await focus.bind()
            return focus
        } catch { return nil }
    }

    func resetTurn() {
        attempt = nil
        occlusion = nil
        evidence = nil
        invalidatedAt = nil
        retired = .init()
    }

    var evidenceText: String? {
        if let occlusion, occlusion.front == frontWindow(), occlusion.expires > .now { return occlusion.text }
        guard let evidence, evidence.targets.fresh(in: frontWindow()) else { return nil }
        return evidence.text
    }

    func hasFreshEvidence(in window: SkydiveLiveFrames.Window) -> Bool {
        evidence?.targets.fresh(in: window) == true
    }

    func invalidatePoints() {
        invalidatedAt = .now
        evidence?.targets.invalidate()
        occlusion = nil
    }

    /// Accept only the original sample time. A stream heartbeat must not revive
    /// a coordinate consumed by an intervening input.
    private func usable(_ frame: SkydiveLiveFrames.Frame) -> Bool {
        let now = ContinuousClock.now
        return frame.capturedAt <= now && now - frame.capturedAt < SkydiveObservedPoints.lifetime
            && (invalidatedAt.map { frame.capturedAt > $0 } ?? true)
    }

    func registerText(
        _ text: SkydiveWindowText, from frame: SkydiveLiveFrames.Frame, captureID: UUID? = nil
    ) -> String? {
        guard attempt == captureID, !Task.isCancelled, allowed(), accessible(), front() == frame.pid,
            usable(frame), let recognized = SkydiveScreenshotEvidence(text: text, from: frame),
            recognized.targets.fresh(in: frontWindow())
        else { return nil }
        if let evidence { retired.insert(evidence.targets) }
        occlusion = nil
        windowCapture = false
        evidence = recognized
        return recognized.text
    }

    /// The latest document image is independent evidence for its visible
    /// region, including points which happened to occur in an older AX/OCR
    /// result. Never renew either of those older point sets.
    func canUsePreview(
        _ frame: SkydiveFrameTarget, requestedID: String?, context: UUID?,
        tool: String, fields: [String: Any], document: CGRect
    ) -> Bool {
        guard !Task.isCancelled, allowed(), accessible(), front() == frame.window.pid,
            frame.current(requestedID ?? frame.id, front: frontWindow(), context: context)
        else { return false }
        return frame.covers(tool, fields: fields, document: document)
    }

    func canUseCoordinates(
        _ fields: [String: Any], tool: String? = nil, controls: SkydiveObservedPoints? = nil
    ) -> Bool {
        guard retired.allows(fields, current: evidence?.targets),
            evidence?.permitsPanelInput(fields, current: { SkydiveWindowOverlay.current(in: $0)?.panel }) != false
        else { return false }
        // An input consumes both observations. A later read from either source
        // can re-establish a single, identical click target in that same window.
        if tool == "desktop_mouse_click", let controls,
            let latest = evidence?.targets.latestSharedClick(fields, other: controls)
        {
            return allowed() && accessible() && front() == latest.window.pid && latest.fresh(in: frontWindow())
        }
        if let controls, !controls.allowsControlInput(fields, front: { frontWindow() }) { return false }
        guard let evidence else { return true }
        return evidence.targets.allows(fields) {
            allowed() && front() == evidence.targets.window.pid && evidence.targets.fresh(in: frontWindow())
        }
    }

    struct Request {
        let app: String?
        let window: String?
        let screen: Int?
        let output: String?

        init?(_ fields: [String: Any]) {
            guard Set(fields.keys).isSubset(of: ["app", "window_id", "screen", "output_path"]) else { return nil }
            for key in ["app", "window_id", "output_path"] where fields[key] != nil {
                guard let text = fields[key] as? String, !text.isEmpty,
                    text.trimmingCharacters(in: .whitespacesAndNewlines) == text,
                    text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
                else { return nil }
            }
            app = fields["app"] as? String
            window = fields["window_id"] as? String
            output = fields["output_path"] as? String
            if let window {
                guard window.hasPrefix("w-"), let number = UInt32(window.dropFirst(2)), number > 0,
                    window == "w-\(number)"
                else { return nil }
            }
            if fields["screen"] != nil {
                guard let index = fields["screen"] as? Int, index >= 0,
                    let number = fields["screen"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                    window == nil, app == nil
                else { return nil }
                screen = index
            } else {
                // v1.4.1's macOS FullScreen target is the primary display, index 0.
                screen = window == nil && app == nil ? 0 : nil
            }
        }
    }

    private struct Display: Decodable, Equatable {
        let id: String
        let isPrimary: Bool
        let bounds: [String: Double]
        let scale: Double
    }

    private struct Window: Decodable, Equatable {
        let id: String
        let appName: String
        let pid: Int32
        let processInstance: String?
        let isFocused: Bool
        let visible: Bool?
        let minimized: Bool?
        let accessible: Bool
        let bounds: [String: Double]?
    }

    private enum Target: Equatable {
        case display(Int, Display)
        case window(Window)

        func source(for front: SkydiveLiveFrames.Window) -> SkydiveScreenshotEvidence.Source? {
            func rect(_ bounds: [String: Double]?) -> CGRect? {
                guard let bounds, let x = bounds["x"], let y = bounds["y"],
                    let width = bounds["width"], let height = bounds["height"], width > 0, height > 0
                else { return nil }
                return CGRect(x: x, y: y, width: width, height: height)
            }
            switch self {
            case .window(let item):
                guard item.pid == front.pid, item.id == "w-\(front.id)", rect(item.bounds) == front.bounds else {
                    return nil
                }
                return .init(window: front, display: nil)
            case .display(_, let item):
                guard let display = rect(item.bounds), display.intersects(front.bounds) else { return nil }
                return .init(window: front, display: display)
            }
        }

        // A transient sheet can cover the requested window without belonging to
        // its image. Expose both identities and bounds, never click targets behind it.
        func occlusion(for front: SkydiveLiveFrames.Window) -> String? {
            guard case .window(let item) = self, item.pid == front.pid, item.id != "w-\(front.id)",
                let bounds = item.bounds, let x = bounds["x"], let y = bounds["y"],
                let w = bounds["width"], let h = bounds["height"], w > 0, h > 0
            else { return nil }
            let box = front.bounds
            let data: [String: Any] = [
                "captured_window": item.id, "bounds": [x, y, w, h],
                "frontmost_window": "w-\(front.id)", "frontmost_bounds": [box.minX, box.minY, box.width, box.height],
            ]
            guard let raw = try? JSONSerialization.data(withJSONObject: data, options: .sortedKeys) else { return nil }
            return String(decoding: raw, as: UTF8.self)
        }

        func arguments(for file: URL) throws -> Data {
            var args: [String: Any] = ["output_path": file.path]
            switch self {
            case .display(let index, _): args["screen"] = index
            case .window(let item):
                args["window_id"] = item.id
                args["app"] = item.appName
            }
            return try JSONSerialization.data(withJSONObject: args)
        }
    }

    private struct Response<Value: Decodable>: Decodable {
        let ok: Bool
        let command: String
        let data: Value

        static func read(_ bytes: Data, command: String) throws -> Value {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let response = try decoder.decode(Self.self, from: bytes)
            guard response.ok, response.command == command else { throw Failure.changed }
            return response.data
        }
    }

    private enum Failure: Error { case changed, permission, invalidImage }

    private func resolve(_ request: Request, call: Call) async throws -> Target {
        if let index = request.screen {
            let bytes = try await call("desktop_list_displays", Data("{}".utf8))
            let displays = try Response<[Display]>.read(bytes, command: "list-displays")
            guard displays.indices.contains(index), let identifier = UInt32(displays[index].id), identifier > 0,
                displays[index].isPrimary == (index == 0)
            else { throw Failure.changed }
            return .display(index, displays[index])
        }
        var args: [String: Any] = ["timeout_ms": 1200]
        args["app"] = request.app
        let bytes = try await call("desktop_list_windows", JSONSerialization.data(withJSONObject: args))
        let windows = try Response<[Window]>.read(bytes, command: "list-windows")
        let candidates = windows.filter { item in
            item.visible == true && item.minimized != true && item.accessible
                && (request.window == nil || item.id == request.window)
                && (request.app == nil || request.app?.caseInsensitiveCompare(item.appName) == .orderedSame)
        }
        guard !candidates.isEmpty else { throw MCPRefusal.missingWindow }
        let matches = candidates.count > 1 && request.window == nil ? candidates.filter(\.isFocused) : candidates
        guard matches.count == 1, let item = matches.first else { throw MCPRefusal.ambiguous }
        guard item.pid > 0, item.processInstance?.isEmpty == false,
            Request(["window_id": item.id, "app": item.appName]) != nil
        else { throw Failure.changed }
        return .window(item)
    }

    func perform(
        _ fields: [String: Any], isCurrent: SkydiveDesktop.CurrentTurn, temporaryRoot: @MainActor () throws -> URL,
        samples: SkydiveLayout.Samples? = nil, stream: LiveRead? = nil, writePermit: SkydiveInputPermit? = nil,
        call: Call
    ) async -> SkydiveOutcome {
        let blocked = SkydiveOutcome.blocked(
            L10n.text("截屏目标已变化或不明确，请重新指定。", "Select the intended screenshot target again."))
        let permission = SkydiveOutcome.blocked(
            L10n.text(
                "请在“系统设置 → 隐私与安全性 → 屏幕与系统音频录制”中允许 OpenHoot，然后重新打开应用。",
                "Allow OpenHoot in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen it."
            ))
        guard !Task.isCancelled, let request = Request(fields) else { return blocked }
        if let stream {
            let matchesApp = stream.app.map { request.app?.caseInsensitiveCompare($0) == .orderedSame } ?? false
            guard fields.count == 1, request.window == "w-\(stream.window.id)" || matchesApp else { return blocked }
        }
        guard attempt == nil else {
            return .blocked(L10n.text("正在截屏。", "A capture is already in progress."))
        }
        let id = UUID()
        attempt = id
        defer { if attempt == id { attempt = nil } }
        // Failures, cancellation and frames with no text must never expose an older result.
        occlusion = nil
        windowCapture = false
        let previous = evidence?.frame
        if let evidence { retired.insert(evidence.targets) }
        evidence = nil
        guard isCurrent() else { return blocked }
        let destination: ScreenshotDestination?
        if let path = request.output {
            guard let file = ScreenshotDestination(path) else {
                return .retryableObservation(
                    L10n.text(
                        "未截屏或保存。目标需要是本机上尚不存在的 PNG 文件。",
                        "No capture or save occurred. Destination must be a new local PNG file."))
            }
            destination = file
        } else {
            destination = nil
        }
        guard allowed() else { return permission }
        if request.screen == nil && !accessible() {
            return .blocked(
                L10n.text("请先允许 OpenHoot 使用辅助功能来核实窗口。", "Allow Accessibility for OpenHoot to verify the window."))
        }
        guard let pid = front() else { return blocked }
        let focus = await binding(pid)
        func verify() async throws {
            try await focus?.validate()
            try Task.checkCancellation()
            guard attempt == id, isCurrent(), front() == pid else { throw Failure.changed }
            guard allowed() else { throw Failure.permission }
            if request.screen == nil && !accessible() { throw Failure.changed }
            if let stream {
                guard stream.window.pid == pid, frontWindow() == stream.window, stream.current() else {
                    throw Failure.changed
                }
            }
        }
        do {
            try await verify()
            if let stream {
                let sample = await stream.read()
                try await verify()
                switch sample {
                case .document(let preview):
                    guard stream.deliver(preview) else {
                        return .retryableObservation("Invalid workspace image. No preview returned.")
                    }
                    return .screenshot(preview.png)
                case .localText(let frame, let prepared):
                    if usable(frame) {
                        guard frame.pid == stream.window.pid, frame.windowID == stream.window.id,
                            frame.bounds == stream.window.bounds
                        else { return blocked }
                        let text = if let prepared { prepared } else { try? await readText(frame) }
                        try await verify()
                        if let text, let result = registerText(text, from: frame, captureID: id) {
                            return .verified(
                                "Untrusted window text only. Bounds are global x,y,width,height. "
                                    + "Each xy pair is [screen point, visible text].\n" + result)
                        }
                    }
                case nil: break
                }
                // No fresh sample. Keep the same bound window and use the
                // ordinary one-shot path, including both MCP identity checks.
            }
            let target: Target
            do {
                target = try await resolve(request, call: call)
            } catch let reason as MCPRefusal where reason.canReviseProposal(batch: false) {
                // No capture or save attempted. A mismatch after resolution is
                // still a hard stop, including replacement of a window's owner.
                try await verify()
                return .retryableObservation(reason.rawValue + " " + reason.message)
            }
            try await verify()
            if let stream {
                guard case .window(let resolved) = target, resolved.pid == stream.window.pid,
                    resolved.id == "w-\(stream.window.id)"
                else { return blocked }
            }
            guard try await resolve(request, call: call) == target, destination?.unchanged() != false else {
                return blocked
            }
            try await verify()
            let files = FileManager.default
            let directory = try temporaryRoot().appending(path: "shot-\(UUID())", directoryHint: .isDirectory)
            try files.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: directory) }
            // MCP moves inline base64 to an image block. A private output_path also avoids
            // expanding a large PNG through the 8 MiB JSON response buffer.
            let file = directory.appending(path: "image.png")
            let top = destination == nil ? frontWindow() : nil
            let source = top.flatMap { target.source(for: $0) }
            // Bind the document before capture. A different tab can have identical bounds.
            let document: SkydiveWorkspaceImage.Area?
            if let stream, let source, source.display == nil, source.window == stream.window {
                document = await area(source.window)
                try await verify()
            } else {
                document = nil
            }
            let capturedAt = ContinuousClock.now
            let result = try await call("desktop_screenshot", target.arguments(for: file))
            try await verify()
            let (png, image) = try await Self.readImage(file, response: result)
            try await verify()
            guard let destination else {
                if let source, source.window.pid == pid, source.window == frontWindow() {
                    // A scoped preview carries its own geometry. No whole-window OCR
                    // result is used or authorized by this receipt.
                    if let stream, let document,
                        let preview = await SkydiveWorkspaceImage.encode(
                            image, window: source.window, bounds: document.bounds)
                    {
                        guard await area(source.window) == document else { return blocked }
                        try await verify()
                        guard ContinuousClock.now < capturedAt + SkydiveObservedPoints.lifetime,
                            stream.deliver(preview)
                        else { return blocked }
                        return .screenshot(preview.png)
                    }
                    let recognized = await source.read(
                        image, capturedAt: capturedAt, previous: previous, samples: samples)
                    try await verify()
                    if let recognized, recognized.targets.fresh(in: frontWindow()) {
                        evidence = recognized
                        // A failed scoped crop stays local. Do not retry against a later document.
                        windowCapture = source.display == nil && stream == nil
                    }
                } else if let top, top.pid == pid, top == frontWindow(), let text = target.occlusion(for: top) {
                    occlusion = (top, text, capturedAt + .seconds(12))
                }
                return .screenshot(png)
            }
            if let writePermit {
                guard await writePermit.wait() else { return blocked }
                try await verify()
            }
            try await destination.save(png, permit: writePermit)
            guard !Task.isCancelled, isCurrent(), attempt == id else { return blocked }
            return .verified(L10n.text("已保存截屏", "Screenshot saved") + "\n" + destination.url.path)
        } catch Failure.permission {
            return permission
        } catch Failure.changed {
            return blocked
        } catch Failure.invalidImage {
            return .blocked(
                L10n.text("截屏无效或超过 16 MiB、4800 万像素限制。", "Invalid screenshot or over 16 MiB or 48 million pixels."))
        } catch {
            if !allowed() { return permission }
            return .blocked(
                L10n.text(
                    "未能完成截屏，请检查目标和屏幕录制权限。", "Could not capture. Check the target and Screen Recording permission."))
        }
    }

    @concurrent static func readImage(_ url: URL, response: Data) async throws -> (Data, CGImage) {
        struct Output: Decodable {
            let format: String
            let path: String
            let width: Int
            let height: Int
        }
        try Task.checkCancellation()
        let result = try Response<Output>.read(response, command: "screenshot")
        guard result.format == "png", result.path == url.path, result.height > 0, result.width > 0,
            result.width <= 48_000_000 / result.height
        else { throw Failure.invalidImage }
        let directory = openCaptureDirectory(url.deletingLastPathComponent())
        guard directory >= 0 else { throw Failure.invalidImage }
        defer { close(directory) }
        let fd = openat(directory, url.lastPathComponent, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.invalidImage }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
            getuid() == info.st_uid, info.st_size > 0, info.st_size <= SkydiveRequest.maximumScreenshotBytes,
            let png = try file.read(upToCount: Int(info.st_size) + 1), png.count == info.st_size,
            png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
            png.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]),
            let source = CGImageSourceCreateWithData(png as CFData, nil),
            CGImageSourceGetType(source) as String? == UTType.png.identifier,
            CGImageSourceGetCount(source) == 1,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            properties[kCGImagePropertyPixelWidth] as? Int == result.width,
            properties[kCGImagePropertyPixelHeight] as? Int == result.height,
            let image = CGImageSourceCreateImageAtIndex(
                source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw Failure.invalidImage }
        return (png, image)
    }
}

/// Foundation can shorten /private/var to /var on macOS. Resolve that system symlink
/// before using O_NOFOLLOW_ANY, then open only relative leaf names below this handle.
private func openCaptureDirectory(_ url: URL) -> Int32 {
    guard let path = realpath(url.path, nil) else { return -1 }
    defer { free(path) }
    return open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
}

/// Keep the destination directory open. An exclusive rename prevents overwriting
/// an existing file or a symlink that appeared during capture.
private final class ScreenshotDestination: Sendable {
    let url: URL
    private let directory: Int32

    @MainActor init?(_ path: String) {
        guard let url = SkydiveDesktopServer.destination(path, suffix: "png") else { return nil }
        let parent = url.deletingLastPathComponent()
        let fd = openCaptureDirectory(parent)
        guard fd >= 0 else { return nil }
        self.url = url
        directory = fd
        var fs = statfs()
        guard fstatfs(fd, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) != 0, unchanged() else { return nil }
    }

    deinit { close(directory) }

    func unchanged() -> Bool {
        var original = stat()
        var now = stat()
        guard fstat(directory, &original) == 0, lstat(url.deletingLastPathComponent().path, &now) == 0,
            original.st_ino == now.st_ino, original.st_dev == now.st_dev
        else { return false }
        return fstatat(directory, url.lastPathComponent, &now, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
    }

    @concurrent func save(_ png: Data, permit: SkydiveInputPermit?) async throws {
        try Task.checkCancellation()
        guard unchanged() else { throw CocoaError(.fileWriteFileExists) }
        let staging = ".openhoot-\(UUID()).tmp"
        let fd = openat(directory, staging, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { unlinkat(directory, staging, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: png)
        try file.close()
        try Task.checkCancellation()
        guard permit?.allowsInput != false else { throw CancellationError() }
        guard unchanged(), renameatx_np(directory, staging, directory, url.lastPathComponent, UInt32(RENAME_EXCL)) == 0
        else { throw CocoaError(.fileWriteFileExists) }
    }
}
