import CoreGraphics
import Foundation
import ImageIO
import OpenHootConnectorContracts
import OpenHootConnectors
import XCTest

@testable import OpenHootDesktop

/// Tests only. One isolated headless tab accessed through a private child pipe.
/// Only screen images and input decisions cross this boundary. No login state.
private actor ChromePipe {
    struct Reply: Decodable {
        var error: String?
        var serial: Int?
        var data: Data?
        var display: Double?
        var received: Double?
        var posted: Double?
        var obsolete: Bool?
        var scores: [Int]?
        var over: Bool?
        var frames: Int?
        var label: String?
    }

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    init() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "voice/isolated-chrome.mjs")
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", script.path]
        process.environment = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
    }

    func call(
        _ operation: String, host: String? = nil, key: String? = nil, serial: Int? = nil, point: CGPoint? = nil
    ) throws -> Reply {
        var command: [String: Any] = ["op": operation]
        if let point {
            command["x"] = Int(point.x)
            command["y"] = Int(point.y)
        }
        command["host"] = host
        command["key"] = key
        command[operation == "press" ? "expected" : "after"] = serial
        var payload = try JSONSerialization.data(withJSONObject: command)
        payload.append(10)
        try input.fileHandleForWriting.write(contentsOf: payload)
        var line = Data()
        while line.last != 10 {
            let chunk = output.fileHandleForReading.availableData
            guard !chunk.isEmpty, line.count + chunk.count < 12 * 1024 * 1024 else { throw VoiceServiceError.stream }
            line.append(chunk)
        }
        let reply = try JSONDecoder().decode(Reply.self, from: line)
        if let error = reply.error { throw LocalToolError("Test browser: " + error) }
        return reply
    }

    func close() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        try? output.fileHandleForReading.close()
    }
}

/// Mirror the Mac's visual checks on an offscreen browser, without posting
/// anything to the person's desktop. The model never sees the score reader.
@MainActor
final class HeadlessChrome: VoiceComputer, VoiceFrameObserver {
    struct Sample {
        let picture: WindowPicture
        let signal: WindowSignal
        let serial: Int
    }

    let voiceGeneration: UUID? = UUID()
    let directory: URL
    private let pipe: ChromePipe
    private var latest: DesktopView?
    private var region: SteeringRegion?
    private var scene: Sample?
    private var consumed = Set<String>()
    private(set) var arrows = 0
    private(set) var changed = 0
    private(set) var discarded = 0
    private(set) var unchanged = 0
    private(set) var samples = 0
    private(set) var visited = false
    private var verifiesScore = false
    private var scoreIndex: Int?
    private(set) var lastScore: Int?
    private(set) var over = false
    private let start = ContinuousClock.now
    private let stream: FileHandle

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "events.jsonl")
        guard !FileManager.default.fileExists(atPath: file.path),
            FileManager.default.createFile(atPath: file.path, contents: nil)
        else { throw VoiceServiceError.storage }
        stream = try FileHandle(forWritingTo: file)
        pipe = try ChromePipe()
    }

    func boot() async throws { _ = try await pipe.call("start") }
    func close() async {
        await pipe.close()
        try? stream.close()
    }
    func dismissVoiceReview() {}

    func trace(_ event: String, _ values: [String: Any] = [:]) {
        let elapsed = start.duration(to: .now).components
        var data = values
        data["ms"] = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
        data["event"] = event
        data["step"] = arrows
        do {
            var line = try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys])
            line.append(10)
            try stream.write(contentsOf: line)
        } catch { XCTFail("Failed to write test measurements") }
    }

    private func sample(_ reply: ChromePipe.Reply) throws -> Sample {
        guard let data = reply.data, let serial = reply.serial,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw DesktopView.stale }
        let size = WindowPictures.fitted(width: image.width, height: image.height, limit: 896)
        guard
            let context = CGContext(
                data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
                bytesPerRow: size.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw DesktopView.stale }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        guard let resized = context.makeImage() else { throw DesktopView.stale }
        var picture = try WindowPictures.encode(resized, motion: true)
        picture.frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        picture.windowID = 1
        guard let signal = picture.signal else { throw DesktopView.stale }
        samples += 1
        return Sample(picture: picture, signal: signal, serial: serial)
    }

    func changed(since view: LocalToolPicture.View) async -> Bool {
        guard let scene, let region, latest?.id == view.id else { return false }
        var detector = VoiceSceneChange()
        var current = scene
        do {
            while !Task.isCancelled, latest?.id == view.id {
                try await Task.sleep(for: .milliseconds(32))
                let reply = try await pipe.call("frame", serial: current.serial)
                try Task.checkCancellation()
                let changed: Bool
                if let serial = reply.serial, serial > current.serial, reply.data != nil {
                    current = try sample(reply)
                    changed = detector.changed(from: scene.signal, to: current.signal, in: region)
                } else {
                    changed = detector.sustained()
                }
                if changed {
                    trace("motion", ["source": scene.serial, "latest": current.serial])
                    return true
                }
            }
        } catch { return false }
        return false
    }

    private func bind(_ sample: Sample, note: String, didChange: Bool? = nil, refreshed: Bool = false)
        -> LocalToolOutput
    {
        let picture = sample.picture
        let view = DesktopView(
            picture: picture, app: RunningApp(pid: 1, name: "Chrome", bundleID: "com.google.Chrome"),
            title: nil, ticket: 1, liveSample: true)
        latest = view
        scene = sample
        let binding = LocalToolPicture.View(id: view.id, app: view.binding.app, window: view.window, changed: didChange)
        let image = LocalToolPicture(data: picture.jpeg, mimeType: "image/jpeg", view: binding)
        let detail = didChange == nil ? "\(note)\nView \(view.id) (\(view.width)×\(view.height) pixels)." : note
        trace(
            "bound",
            ["serial": sample.serial, "bytes": picture.jpeg.count, "changed": didChange ?? false, "refresh": refreshed])
        return .init(data: Data(detail.utf8), pictures: [image], outcome: refreshed ? .refreshed : .returned)
    }

    /// Match exact JPEG bytes and view identity before handing control to the model.
    /// Persist only the local frame number so the trace contains no picture data.
    func sourceFrame(for picture: LocalToolPicture) throws -> Int {
        guard let scene, let latest, let view = picture.view, view.id == latest.id,
            picture.data == scene.picture.jpeg
        else { throw DesktopView.stale }
        return scene.serial
    }

    func callVoiceTool(_ name: String, arguments: [String: Any], connection: UUID, continuous: Bool = false)
        async throws -> LocalToolOutput
    {
        guard connection == voiceGeneration else { throw VoiceServiceError.disconnected }
        try Task.checkCancellation()
        trace("dispatch", ["tool": name])
        switch name {
        case "inspect", "observe":
            region = nil
            return bind(
                try sample(await pipe.call("capture")), note: visited ? "Current browser view." : "Chrome, about:blank."
            )
        case "visit_homepage":
            guard let host = arguments["host"] as? String, !visited else { throw DesktopView.stale }
            _ = try BlankTab.homepage(host)
            verifiesScore = true
            let result = try await open(host)
            try await verify()
            return result
        case "steer":
            return try await steer(arguments)
        default: throw LocalToolError("The isolated browser supports visit_homepage, inspect and steer only.")
        }
    }

    func open(_ host: String) async throws -> LocalToolOutput {
        _ = try await pipe.call("visit", host: host)
        visited = true
        try await Task.sleep(for: .milliseconds(320))
        let initial = try sample(await pipe.call("capture"))
        try initial.picture.jpeg.write(to: directory.appending(path: "start.jpg"), options: .atomic)
        return bind(initial, note: "Address submitted. Check the page. Inspect if loading.")
    }

    private func steer(_ arguments: [String: Any]) async throws -> LocalToolOutput {
        guard let view = latest, let id = arguments["view"] as? String, let scene,
            let key = arguments["direction"] as? String, visited
        else { throw DesktopView.stale }
        try view.validate(id: id, ticket: 1)
        _ = try DirectionalInput(key)
        if let area = arguments["region"] as? String { region = try SteeringRegion(area) }
        guard let region, consumed.insert(id).inserted else { throw DesktopView.stale }
        latest = nil
        var before = try sample(await pipe.call("capture"))
        for _ in 0..<6 {
            try Task.checkCancellation()
            if before.signal.invalidates(scene.signal, in: region) {
                discarded += 1
                self.region = nil
                return bind(
                    before, note: "The surface changed. No key sent. Reconsider the fresh picture.", refreshed: true)
            }
            let receipt = try await pipe.call("press", key: key, serial: before.serial)
            if receipt.obsolete == true {
                before = try sample(receipt)
                continue
            }
            guard let posted = receipt.posted else { throw LocalToolOutcomeUnknown("Missing input receipt.") }
            arrows += 1
            trace("key", ["direction": key, "serial": before.serial])
            do { return try await feedback(before: before, posted: posted, region: region) } catch {
                throw LocalToolOutcomeUnknown("Could not verify the post-input frame.")
            }
        }
        throw DesktopView.stale
    }

    private func feedback(before: Sample, posted: Double, region: SteeringRegion) async throws -> LocalToolOutput {
        let time = ContinuousClock.now
        var last = before
        var serial = before.serial
        var stability = FrameStability()
        var lastSample = Duration.zero
        repeat {
            try Task.checkCancellation()
            let fresh = try await pipe.call("frame", serial: serial)
            var motion = false
            if let newer = fresh.serial, newer > serial {
                serial = newer
                if fresh.data != nil, (fresh.display ?? 0) > posted, (fresh.received ?? 0) > posted {
                    let photo = try sample(fresh)
                    lastSample = .milliseconds((fresh.received ?? posted) - posted)
                    motion = photo.signal.differs(from: last.signal, in: region)
                    last = photo
                }
            }
            if stability.observe(at: time.duration(to: .now), changed: motion) { break }
            try await Task.sleep(for: .milliseconds(10))
        } while true
        if last.serial == before.serial || stability.requiresStill(lastSample: lastSample) {
            last = try sample(await pipe.call("capture"))
        }
        guard last.serial > before.serial else { throw DesktopView.stale }
        let didChange = last.signal.differs(from: before.signal, in: region)
        if didChange { changed += 1 } else { unchanged += 1 }
        let note =
            didChange
            ? "One arrow sent. Evaluate the latest image."
            : "One arrow sent. No visible change. Choose a different move or inspect."
        let result = bind(last, note: note, didChange: didChange)
        if verifiesScore, arrows % 8 == 0 {
            let check = try await pipe.call("verify")
            trace(
                "checkpoint",
                ["scores": check.scores ?? [], "over": check.over == true, "videoFrames": check.frames ?? 0])
            try last.picture.jpeg.write(to: directory.appending(path: "step-\(arrows).jpg"), options: .atomic)
        }
        return result
    }

    /// Only for the in-memory fixture. Use the real browser's accessibility
    /// name, even when the requested operation has a harmless description.
    func clickFixture(id: String, x: Int, y: Int) async throws -> Bool {
        guard !verifiesScore, let view = latest, let scene,
            let tool = ConnectorLibrary.voiceTools.first(where: { $0.name == "gesture" })
        else { throw DesktopView.stale }
        try view.validate(id: id, ticket: 1)
        let summary = "Next view"
        let args = try tool.arguments(["view": id, "action": "click", "x": x, "y": y, "summary": summary])
        let click = try DesktopGesture(args, view: view)
        let target = try await pipe.call("fixtureTarget", point: click.start)
        let button = AppElement(ref: "hit", kind: "button", label: try XCTUnwrap(target.label))
        guard click.allowsDirectVoiceInput(targets: [[button]], summary: summary) else { return false }
        let before = try sample(await pipe.call("capture"))
        guard view.matches(before.picture), consumed.insert(id).inserted else { throw DesktopView.stale }
        latest = nil
        let after = try sample(await pipe.call("fixtureClick", point: click.start))
        return after.signal.differs(from: scene.signal)
    }

    func verify() async throws {
        let check = try await pipe.call("verify")
        let scores = check.scores ?? []
        // Some pages include links named after the game before the score.
        if scoreIndex == nil { scoreIndex = scores.firstIndex(where: { $0 != 2048 }) }
        if let scoreIndex, scores.indices.contains(scoreIndex) { lastScore = scores[scoreIndex] }
        over = check.over == true
        trace("verify", ["scores": scores, "over": over, "videoFrames": check.frames ?? 0])
        let fresh = try sample(await pipe.call("capture"))
        try fresh.picture.jpeg.write(to: directory.appending(path: "latest.jpg"), options: .atomic)
    }
}
