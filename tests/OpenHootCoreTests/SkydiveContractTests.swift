import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootApplication

final class SkydiveContractTests: XCTestCase {
    func testScreenChangePreservesSampleTimeAndAcceptsUndatedPeers() throws {
        typealias Change = SkydiveScreenContext.Change
        let bounds = CGRect(x: -30, y: 40, width: 180, height: 90)
        let sample = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
        for time in [nil, sample] {
            let change = try XCTUnwrap(Change(bounds: bounds, changedPercent: 65, capturedUptimeMS: time))
            let context = SkydiveScreenContext(id: UUID(), app: "Editor", change: change)
            let data = try JSONEncoder().encode(context)
            XCTAssertEqual(try JSONDecoder().decode(SkydiveScreenContext.self, from: data), context)
            XCTAssertEqual(String(decoding: data, as: UTF8.self).contains("capturedUptimeMS"), time != nil)
        }
        for invalid in [-1, Int.max] {
            XCTAssertNil(Change(bounds: bounds, capturedUptimeMS: invalid))
            let data = Data(
                """
                {"id":"\(UUID())","x":0,"y":0,"width":10,"height":10,"capturedUptimeMS":\(invalid)}
                """.utf8)
            XCTAssertThrowsError(try JSONDecoder().decode(Change.self, from: data))
        }
    }

    func testObserverMayOnlyReplacePlainVisualRefreshOnTheExpectedSurface() throws {
        func decode(_ action: SkydiveAction) throws -> SkydiveAction {
            try JSONDecoder().decode(SkydiveAction.self, from: JSONEncoder().encode(action))
        }
        var refresh = SkydiveAction(target: "desktop_snapshot", arguments: Data("{}".utf8))
        refresh.expectedSurface = UUID()
        refresh.prefersWorkspace = true
        refresh.previewOnly = true
        XCTAssertEqual(try decode(refresh).previewOnly, true)
        for var other in [
            SkydiveAction(target: "desktop_press", arguments: Data("{}".utf8)),
            SkydiveAction(target: "desktop_snapshot", arguments: SkydiveAction.receiptSnapshot),
            SkydiveAction(target: "desktop_snapshot", arguments: Data("{}".utf8), focusID: UUID()),
        ] {
            other.expectedSurface = UUID()
            other.prefersWorkspace = true
            other.previewOnly = true
            XCTAssertThrowsError(try decode(other))
        }
        refresh.expectedSurface = nil
        XCTAssertThrowsError(try decode(refresh))
    }

    func testVisualControlRequiresSharingAndCompatibleDesktopTools() throws {
        func catalog(_ coordinates: Bool) -> Data {
            let fields = coordinates ? #""from_xy":{"type":"string"},"to_xy":{"type":"string"}"# : ""
            return Data(
                """
                [{"name":"desktop_drag","description":"Drag","inputSchema":{"type":"object","properties":{\(fields)}}},
                {"name":"desktop_snapshot","description":"Read","inputSchema":{"type":"object","properties":{}}},
                {"name":"desktop_press","description":"Press","inputSchema":{"type":"object","properties":{"combo":{"type":"string"}}}}]
                """.utf8)
        }
        let all = catalog(true)
        XCTAssertFalse(try SkydiveTools(catalog: all, control: true).supportsControl)
        XCTAssertFalse(try SkydiveTools(catalog: all, previewCoordinates: true).supportsControl)
        XCTAssertFalse(
            try SkydiveTools(catalog: catalog(false), previewCoordinates: true, control: true).supportsControl)
        let shared = try SkydiveTools(catalog: all, previewCoordinates: true, control: true)
        XCTAssertTrue(shared.supportsControl)
        XCTAssertTrue(String(decoding: shared.plannerDefinitions, as: UTF8.self).contains("desktop_control"))
        XCTAssertFalse(try XCTUnwrap(shared.catalog).contains("desktop_control"))

        let hold = SkydiveKeyHold.name
        let args = Data(#"{"keys":["left","up"],"duration_ms":160}"#.utf8)
        for disabled in [
            try SkydiveTools(catalog: all, control: true),
            try SkydiveTools(catalog: all, previewCoordinates: true),
            try SkydiveTools(catalog: all, screenshots: false, previewCoordinates: true, control: true),
            try SkydiveTools(catalog: catalog(false), previewCoordinates: true, control: true),
        ] {
            XCTAssertFalse(String(decoding: disabled.plannerDefinitions, as: UTF8.self).contains(hold))
            XCTAssertThrowsError(try disabled.parse(hold, data: args))
        }
        XCTAssertTrue(String(decoding: shared.plannerDefinitions, as: UTF8.self).contains(hold))
        let native = try XCTUnwrap(shared.catalog)
        XCTAssertFalse(native.contains(hold))
        XCTAssertFalse(native.accepts(hold, arguments: args))
        XCTAssertTrue(native.acceptsAction(hold, arguments: args))
        var action = try shared.parse(hold, data: args)
        XCTAssertFalse(action.isObservation)
        XCTAssertTrue(action.supportsPreview)
        func decode() throws -> SkydiveAction {
            try JSONDecoder().decode(SkydiveAction.self, from: JSONEncoder().encode(action))
        }
        XCTAssertThrowsError(try decode())
        action.prefersWorkspace = true
        XCTAssertThrowsError(try decode())
        action.expectedSurface = UUID()
        XCTAssertEqual(try decode(), action)
        action.anticipateMotion = true
        XCTAssertEqual(try decode(), action)
        action.frameID = "aaaaaaaaaaaa"
        XCTAssertThrowsError(try decode())
    }

    func testMotionSampleIsDistinctFromCompletionAndDoesNotApplyToOrdinaryReads() throws {
        var read = SkydiveAction(target: "desktop_snapshot", arguments: Data("{}".utf8))
        read.anticipateMotion = true
        XCTAssertThrowsError(try JSONDecoder().decode(SkydiveAction.self, from: JSONEncoder().encode(read)))
        let frame = SkydiveActionPreview(
            png: Data([137, 80, 78, 71, 13, 10, 26, 10]), context: UUID(), window: 5,
            bounds: [0, 0, 100, 100], frameID: "aaaaaaaaaaaa", pixelBounds: [0, 0, 100, 100])
        let call = UUID()
        let sample = SkydiveRequest.motionSample(UUID(), command: UUID(), call: call, remainingMS: 100, preview: frame)
        let decoded = try JSONDecoder().decode(SkydiveRequest.self, from: JSONEncoder().encode(sample))
        guard case .motionSample(_, _, let actual, _, let preview) = decoded else { return XCTFail() }
        XCTAssertEqual(actual, call)
        XCTAssertEqual(preview, frame)
        var invalid = frame
        invalid.continuingMotionID = "bbbbbbbbbbbb"
        XCTAssertFalse(invalid.valid)
    }

    func testMotionEvidenceIsBoundToTheChangedFrameAndNormalRelease() throws {
        var frame = SkydiveActionPreview(
            png: Data([137, 80, 78, 71, 13, 10, 26, 10]), context: UUID(), window: 1,
            bounds: [0, 0, 200, 120], frameID: "aaaaaaaaaaaa", pixelBounds: [0, 0, 200, 120],
            captureOffsetMS: 0, changedSinceFrameID: "bbbbbbbbbbbb", capturedUptimeMS: 510)
        frame.motionSinceFrameID = "bbbbbbbbbbbb"
        XCTAssertFalse(frame.valid)
        frame.holdTiming = .init(startedUptimeMS: 10, durationMS: 500, interrupted: true)
        XCTAssertFalse(frame.valid)
        frame.holdTiming = .init(startedUptimeMS: 10, durationMS: 501, interrupted: false)
        XCTAssertFalse(frame.valid)
        frame.holdTiming = .init(startedUptimeMS: 10, durationMS: 500, interrupted: false)
        XCTAssertTrue(frame.valid)
        XCTAssertEqual(try JSONDecoder().decode(SkydiveActionPreview.self, from: JSONEncoder().encode(frame)), frame)
        frame.motionSinceFrameID = "cccccccccccc"
        XCTAssertFalse(frame.valid)
    }

    func testTimedArrowGestureRejectsInvalidChordsDurationsAndExtraFields() {
        func parse(_ input: String) -> SkydiveKeyHold? { SkydiveKeyHold(data: Data(input.utf8)) }
        XCTAssertEqual(parse(#"{"keys":["up"],"duration_ms":40}"#)?.durationMS, 40)
        XCTAssertEqual(parse(#"{"keys":["right","down"],"duration_ms":2500}"#)?.keys, ["right", "down"])
        for keys in [
            "", #""enter""#, #""Up""#, #""left","left""#, #""down","up""#, #""right","left""#,
            #""right","down","left""#, "false",
        ] {
            XCTAssertNil(parse(#"{"keys":[\#(keys)],"duration_ms":100}"#), keys)
        }
        for value in ["39", "2501", "false", "100.1", "100.0", #""100""#, "null", "[]", "{}"] {
            XCTAssertNil(parse(#"{"keys":["up"],"duration_ms":\#(value)}"#), value)
        }
        XCTAssertNil(parse(#"{"keys":["up"],"duration_ms":100,"window_id":"w-3"}"#))
        XCTAssertNil(parse(#"{"keys":"up","duration_ms":100}"#))
        XCTAssertNil(parse(#"{"keys":["right"]}"#))
    }

    func testOnlyMatchingPreflightCanAttachARecoveryViewOnTheSameFocus() {
        let refused = SkydiveOutcome.retryableObservation("PROCESS_FOCUS No key was sent.")
        var key = SkydiveAction(target: "desktop_press")
        let mismatch = SkydiveOutcome.retryableObservation("KEY_DISPATCH_BLOCKED No key was sent.")
        XCTAssertTrue(key.acceptsPreview(mismatch))
        XCTAssertFalse(key.acceptsPreview(mismatch, focusChanged: true))
        XCTAssertFalse(key.acceptsPreview(.retryableObservation("KEY_TARGET_CHANGED No key was sent.")))
        XCTAssertTrue(key.acceptsPreview(refused))
        XCTAssertFalse(key.acceptsPreview(refused, focusChanged: true))
        XCTAssertFalse(key.acceptsPreview(.uncertain("PROCESS_FOCUS No receipt.")))
        XCTAssertFalse(key.acceptsPreview(.retryableObservation("APP_CHANGED")))
        let click = SkydiveAction(target: "desktop_click")
        XCTAssertFalse(click.acceptsPreview(refused))
        let pointer = SkydiveAction(target: "desktop_mouse_click")
        XCTAssertTrue(pointer.acceptsPreview(.displacedPointer))
        let move = SkydiveAction(target: "desktop_mouse_move")
        XCTAssertTrue(move.acceptsPreview(.displacedPointer))
        XCTAssertFalse(move.acceptsPreview(.displacedPointer, focusChanged: true))
        XCTAssertFalse(move.acceptsPreview(.uncertain("Input may have run")))
        XCTAssertFalse(pointer.acceptsPreview(.displacedPointer, focusChanged: true))
        XCTAssertFalse(pointer.acceptsPreview(refused))
        XCTAssertFalse(pointer.acceptsPreview(.retryableObservation("Target changed")))
        XCTAssertFalse(click.acceptsPreview(.displacedPointer))
        XCTAssertFalse(key.acceptsPreview(.displacedPointer))
        key.planID = UUID()
        XCTAssertFalse(key.acceptsPreview(refused))
    }

    func testOnlyASingleFrameBoundDragGetsReplacementEvidenceAfterDisplacement() {
        var drag = SkydiveAction(target: "desktop_drag", arguments: Data(#"{"from_xy":"3,5","to_xy":"8,9"}"#.utf8))
        XCTAssertFalse(drag.acceptsPreview(.displacedPointer))
        drag.frameID = "abcdef012345"
        XCTAssertTrue(drag.acceptsPreview(.displacedPointer))
        XCTAssertFalse(drag.acceptsPreview(.displacedPointer, focusChanged: true))
        XCTAssertFalse(drag.acceptsPreview(.partialGesture(completed: 0, started: 1, total: 1)))
        XCTAssertFalse(drag.acceptsPreview(.uncertain("Gesture may have started")))
        let evidence = SkydiveEvidence()
        XCTAssertTrue(evidence.needsControlRead(drag, result: .displacedPointer, on: UUID(), recovery: .refresh))
        XCTAssertFalse(evidence.needsControlRead(drag, result: .displacedPointer, on: UUID(), recovery: .expired))
        for json in [
            #"{"from_xy":"3,5","to":"@a:e2"}"#, #"{"paths":[[[3,5],[8,9]]]}"#,
            #"{"from_xy":"3,5","to_xy":"8,9","paths":[[[3,5],[8,9]]]}"#,
        ] {
            var other = SkydiveAction(target: "desktop_drag", arguments: Data(json.utf8))
            other.frameID = drag.frameID
            XCTAssertFalse(other.acceptsPreview(.displacedPointer))
        }
    }

    func testImageFramesRespectTransportLimitAndRejectGapsOrLengthChanges() throws {
        let bytes = Data(repeating: 255, count: SkydiveRequest.screenshotChunkBytes)
        let live = AppMessage.skydive(
            .scene(
                UUID(), epoch: 2, command: UUID(), after: "abcdef123456", capturedUptimeMS: 200, context: UUID(),
                png: bytes))
        XCTAssertLessThan(live.json.utf8.count, 1024 * 1024)
        let sample = try JSONDecoder().decode(AppMessage.self, from: Data(live.json.utf8))
        guard case .skydive(.scene(_, 2, _, "abcdef123456", 200, _, let png)) = sample else { return XCTFail() }
        XCTAssertEqual(png, bytes)
        let frame = AppMessage.skydive(
            .screenshotPart(
                UUID(), command: UUID(), call: UUID(),
                offset: 0, total: bytes.count, bytes: bytes, evidence: "sample"))
        XCTAssertLessThan(frame.json.utf8.count, 1024 * 1024)
        let decoded = try JSONDecoder().decode(AppMessage.self, from: Data(frame.json.utf8))
        guard case .skydive(.screenshotPart(_, _, _, _, _, let part, let evidence, let workspace)) = decoded else {
            return XCTFail("Missing image frame")
        }
        XCTAssertEqual(part, bytes)
        XCTAssertEqual(evidence, "sample")
        XCTAssertNil(workspace)
        var preview = SkydiveScreenshotTransfer()
        XCTAssertEqual(preview.append(bytes, offset: 0, total: bytes.count + 1, workspace: true), .incomplete)
        XCTAssertEqual(
            preview.append(Data([2]), offset: bytes.count, total: bytes.count + 1, workspace: false), .invalid)
        var transfer = SkydiveScreenshotTransfer()
        XCTAssertEqual(transfer.append(Data(), offset: 0, total: 0), .invalid)
        XCTAssertEqual(transfer.append(bytes, offset: 0, total: SkydiveRequest.maximumScreenshotBytes + 1), .invalid)
        XCTAssertEqual(transfer.append(bytes, offset: 0, total: bytes.count + 1), .incomplete)
        XCTAssertEqual(transfer.append(bytes, offset: 0, total: bytes.count + 1), .invalid)
        XCTAssertEqual(transfer.append(Data([2, 3]), offset: bytes.count, total: bytes.count + 2), .invalid)
        XCTAssertEqual(transfer.append(Data([1]), offset: bytes.count + 1, total: bytes.count + 1), .invalid)
    }

    func testCatalogContainsOnlyNativeDesktopTools() throws {
        let catalog = Data(
            #"[{"name":"desktop_find","description":"Find","inputSchema":{"type":"object","properties":{}}}]"#.utf8)
        let tools = try SkydiveTools(catalog: catalog)
        let schemas = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: tools.plannerDefinitions) as? [[String: Any]])
        let names = schemas.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        XCTAssertEqual(names, ["desktop_find"])
        for name in [
            "command", "shell", "list_dir", "read_file", "find_file", "codex",
            "open_app", "list_apps", "search", "message", "type_text", "inspect", "press",
        ] {
            XCTAssertThrowsError(try tools.parse(name, data: Data(#"{"target":"Sample"}"#.utf8)))
        }
    }

    func testPlannerGetsNativeSchemasAndConstraints() throws {
        let catalog = Data(
            #"[{"name":"desktop_list_notifications","description":"Native description","inputSchema":{"type":"object","properties":{"count":{"type":"integer","description":"Native units","default":2}},"required":["count"]}}]"#
                .utf8)
        let tools = try SkydiveTools(catalog: catalog)
        XCTAssertTrue(String(decoding: tools.plannerDefinitions, as: UTF8.self).contains("Native units"))
        XCTAssertTrue(String(decoding: tools.plannerDefinitions, as: UTF8.self).contains(#""required":["count"]"#))
        XCTAssertThrowsError(try tools.parse("desktop_list_notifications", data: Data("{}".utf8)))
    }

    @MainActor func testSharedCatalogHelpPreservesEverySignatureAndDistinctWarnings() throws {
        typealias Object = [String: Any]
        let names = ["desktop_click", "desktop_double_click", "desktop_find"]
        let entries: [Object] = names.map { name in
            let help = name == "desktop_find" ? "Traversal deadline" : "Ref wait"
            let properties: [String: Object] = [
                "timeout_ms": ["type": "integer", "default": 800, "description": help],
                "force": ["type": "boolean", "description": "Overrides a safety check"],
            ]
            return [
                "name": name,
                "description": "agent-desktop " + name.dropFirst(8).replacingOccurrences(of: "_", with: " ")
                    + ": Native operation",
                "inputSchema": ["type": "object", "properties": properties, "required": ["timeout_ms"]] as Object,
            ]
        }
        let tools = try SkydiveTools(catalog: JSONSerialization.data(withJSONObject: entries))
        let definitions = try SkydiveResponsePolicy(definitions: tools.plannerDefinitions).mainFunctions.filter {
            $0["name"] as? String != "shell"
        }
        XCTAssertEqual(definitions.compactMap { $0["name"] as? String }, names)
        var help = [String]()
        for tool in definitions {
            XCTAssertEqual(tool["description"] as? String, "Native operation")
            let schema = try XCTUnwrap(tool["parameters"] as? Object)
            XCTAssertEqual(schema["required"] as? [String], ["timeout_ms"])
            let properties = try XCTUnwrap(schema["properties"] as? [String: Object])
            XCTAssertEqual(properties["timeout_ms"]?["type"] as? String, "integer")
            XCTAssertEqual(properties["timeout_ms"]?["default"] as? Int, 800)
            XCTAssertEqual(properties["force"]?["description"] as? String, "Overrides a safety check")
            if let text = properties["timeout_ms"]?["description"] as? String { help.append(text) }
        }
        XCTAssertEqual(help, ["Ref wait", "Traversal deadline"])
    }

    private let excludedTools = [
        "desktop_status", "desktop_version", "desktop_permissions", "desktop_session_start", "desktop_trace_show",
        "desktop_sandbox_exec", "desktop_cursor_overlay_enable", "desktop_skills_get",
        "desktop_key_down", "desktop_key_up", "desktop_mouse_down", "desktop_mouse_up",
        "desktop_future_action", "desktop_vision", "desktop_control", "desktop_plan",
    ]

    private func batchCatalog() throws -> Data {
        let names =
            excludedTools + [
                "desktop_batch", "desktop_list_windows", "desktop_mouse_move", "desktop_screenshot", "desktop_click",
            ]
        let entries: [[String: Any]] = names.map { name in
            var schema: [String: Any] = ["type": "object", "properties": [String: Any]()]
            if name == "desktop_batch" {
                schema["properties"] = ["commands_json": ["type": "string"], "stop_on_error": ["type": "boolean"]]
                schema["required"] = ["commands_json"]
            } else if name == "desktop_mouse_move" || name == "desktop_click" {
                let field = name == "desktop_click" ? "ref_id" : "xy"
                schema["properties"] = [field: ["type": "string"]]
                schema["required"] = [field]
            }
            return ["name": name, "description": name, "inputSchema": schema]
        }
        return try JSONSerialization.data(withJSONObject: entries)
    }

    private func batchTools(previewCoordinates: Bool = false) throws -> SkydiveTools {
        try SkydiveTools(catalog: batchCatalog(), previewCoordinates: previewCoordinates)
    }

    @MainActor func testInteractionCatalogExcludesManagementAndUnpairedInputsFromAllRoutes() throws {
        let native = try SkydiveMCPCatalog(batchCatalog())
        let tools = try batchTools()
        let policy = try SkydiveResponsePolicy(definitions: tools.plannerDefinitions)
        XCTAssertEqual(
            policy.names,
            [
                "desktop_batch", "desktop_list_windows", "desktop_mouse_move", "desktop_screenshot", "desktop_click",
                "shell",
            ])
        let messages = String(decoding: tools.plannerDefinitions, as: UTF8.self)
        for name in excludedTools {
            let command = name.dropFirst("desktop_".count).replacingOccurrences(of: "_", with: "-")
            XCTAssertTrue(native.contains(name))
            XCTAssertFalse(messages.contains(name) || messages.contains(command + "("))
            XCTAssertThrowsError(try tools.parse(name, data: Data("{}".utf8)))
            let compact = Data(#"{"commands_json":[["\#(command)"]]}"#.utf8)
            let steps = #"[{"command":"\#(command)"}]"#
            let wire = try JSONSerialization.data(withJSONObject: ["commands_json": steps])
            XCTAssertThrowsError(try tools.parse("desktop_batch", data: compact))
            XCTAssertThrowsError(try tools.parse("desktop_batch", data: wire))
        }
    }

    func testInteractionOwnersOnlyIncludeReviewedToolsAndHostDelegates() throws {
        let arguments = Data("{}".utf8)
        for name in [
            "desktop_screenshot", "desktop_vision", "desktop_snapshot", "desktop_find", "desktop_get", "desktop_is",
            "desktop_wait", "desktop_list_apps", "desktop_list_displays", "desktop_list_windows",
            "desktop_list_surfaces", "desktop_list_notifications", "desktop_clipboard_get",
        ] {
            XCTAssertEqual(SkydiveCapabilities.owner(of: name), .eye, name)
            XCTAssertEqual(SkydiveCapabilities.owner(of: name, arguments: arguments), .eye, name)
            XCTAssertTrue(SkydiveAction(target: name, arguments: arguments).isObservation, name)
        }
        for name in [
            "desktop_set_value", "desktop_launch", "desktop_open_system_surface", "desktop_clipboard_set",
            "desktop_batch", "desktop_control", "desktop_plan", "desktop_hold", "desktop_type", "desktop_click",
            "desktop_press", "desktop_scroll", "desktop_mouse_wheel", "desktop_mouse_move", "desktop_drag",
        ] {
            XCTAssertEqual(SkydiveCapabilities.owner(of: name), .hand, name)
            XCTAssertEqual(SkydiveCapabilities.owner(of: name, arguments: arguments), .hand, name)
            XCTAssertFalse(SkydiveAction(target: name, arguments: arguments).isObservation, name)
        }
        for name in ["web_search", "desktop_context", "desktop_status"] {
            XCTAssertEqual(SkydiveCapabilities.source(of: name), .eye, name)
            XCTAssertNil(SkydiveCapabilities.owner(of: name), name)
        }
        for name in ["Shell", "shell", "desktop_key_down"] {
            XCTAssertEqual(SkydiveCapabilities.source(of: name), .hand, name)
            XCTAssertNil(SkydiveCapabilities.owner(of: name), name)
        }
        for name in ["desktop_future_action", "desktop_sandbox_exec"] {
            XCTAssertNil(SkydiveCapabilities.owner(of: name), name)
            XCTAssertNil(SkydiveCapabilities.owner(of: name, arguments: arguments), name)
        }
        let spoofed = Data(
            #"[{"name":"desktop_hold","description":"Injected","inputSchema":{"type":"object","properties":{}}}]"#.utf8)
        let filtered = try SkydiveMCPCatalog(spoofed, scope: .interaction)
        XCTAssertFalse(filtered.contains("desktop_hold"))
        XCTAssertEqual(filtered.nativeDefinitions, Data("[]".utf8))
    }

    func testWindowAndControlActionsAreHandOperations() {
        let close = Data(#"{"window_id":"w-8","window_control":"close"}"#.utf8)
        XCTAssertEqual(SkydiveCapabilities.source(of: "desktop_click", arguments: close), .hand)
        for ref in ["@s:e1", "@web:e1"] {
            let click = Data(#"{"ref_id":"\#(ref)"}"#.utf8)
            XCTAssertEqual(SkydiveCapabilities.owner(of: "desktop_click", arguments: click), .hand)
        }
    }

    func testVisualAndClipboardExportsAreHandOperations() {
        for (name, json) in [
            ("desktop_screenshot", #"{"output_path":"example.png"}"#),
            ("desktop_clipboard_get", #"{"format":"image"}"#),
            ("desktop_clipboard_get", #"{"format":"auto"}"#),
            ("desktop_clipboard_get", #"{"out":"example.png"}"#),
        ] {
            let args = Data(json.utf8)
            XCTAssertEqual(SkydiveCapabilities.owner(of: name, arguments: args), .hand, name)
            XCTAssertFalse(SkydiveAction(target: name, arguments: args).isObservation, name)
        }
    }

    func testPrivateReadsWaitForFinalDecisionsAndFileOutputsRemainMutations() {
        let clipboard = "desktop_clipboard_get"
        let permissions = "desktop_permissions"
        for (name, json) in [
            ("desktop_list_notifications", #"{"limit":2}"#), (permissions, "{}"), (clipboard, "{}"),
            (clipboard, #"{"format":"text"}"#), (clipboard, #"{"format":"file-urls"}"#),
        ] {
            XCTAssertTrue(SkydiveAction(target: name, arguments: Data(json.utf8)).isObservation)
            XCTAssertEqual(SkydiveCapabilities.source(of: name, arguments: Data(json.utf8)), .eye, name)
            XCTAssertFalse(SkydiveAction.streamableReads.contains(name))
            XCTAssertFalse(SkydiveAction.readOnlyTools.contains(name))
        }
        for (name, json) in [
            (permissions, #"{"guide":true}"#), (permissions, #"{"request":true}"#), (permissions, "[]"),
            (clipboard, #"{"format":"image"}"#), (clipboard, #"{"format":"auto"}"#),
            (clipboard, #"{"out":"image"}"#), (clipboard, #"{"format":"text","out":"file"}"#),
        ] {
            XCTAssertFalse(SkydiveAction(target: name, arguments: Data(json.utf8)).isObservation)
            XCTAssertEqual(SkydiveCapabilities.source(of: name, arguments: Data(json.utf8)), .hand, name)
        }
    }

    func testFrameIDsStayOutsideNativeMCPAndRequireSharedPreviews() throws {
        let plain = try batchTools()
        let shared = try batchTools(previewCoordinates: true)
        XCTAssertFalse(String(decoding: plain.plannerDefinitions, as: UTF8.self).contains("frame_id"))
        XCTAssertTrue(String(decoding: shared.plannerDefinitions, as: UTF8.self).contains("frame_id"))
        let input = Data(
            #"{"frame_id":"ab0011223344","commands_json":[{"command":"mouse-move","args":{"xy":"70,30"}}]}"#.utf8)
        XCTAssertThrowsError(try plain.parse("desktop_batch", data: input))
        let action = try shared.parse("desktop_batch", data: input)
        XCTAssertEqual(action.frameID, "ab0011223344")
        let wire = try XCTUnwrap(action.arguments)
        XCTAssertFalse(String(decoding: wire, as: UTF8.self).contains("frame_id"))
        XCTAssertTrue(try XCTUnwrap(shared.catalog).accepts("desktop_batch", arguments: wire))
        let invalid = Data(#"{"xy":"70,30","frame_id":"old"}"#.utf8)
        XCTAssertThrowsError(try shared.parse("desktop_mouse_move", data: invalid))
    }

    func testPreviewPointerSchemaReplacesTheNativeAbsoluteOnlyDescription() throws {
        let catalog = Data(
            #"""
            [{"name":"desktop_mouse_click","description":"Click at absolute screen coordinates",
            "inputSchema":{"type":"object","properties":{"xy":{"type":"string","description":"Absolute coordinates"}},"required":["xy"]}}]
            """#.utf8)
        let shared = try SkydiveTools(catalog: catalog, previewCoordinates: true)
        let signature = String(decoding: shared.plannerDefinitions, as: UTF8.self)
        XCTAssertFalse(signature.lowercased().contains("absolute"))
        XCTAssertTrue(signature.contains("Image pixels with frame_id"))
        XCTAssertTrue(signature.contains("including margins"))
        let plain = try SkydiveTools(catalog: catalog, previewCoordinates: false)
        XCTAssertTrue(String(decoding: plain.plannerDefinitions, as: UTF8.self).contains("absolute screen coordinates"))
    }

    func testOnlyTextInputCanRequestAnInlineValueComparison() throws {
        for target in ["desktop_type", "desktop_click"] {
            var action = SkydiveAction(target: target)
            action.checkInsertion = true
            let data = try JSONEncoder().encode(action)
            if target == "desktop_type" {
                XCTAssertEqual(try JSONDecoder().decode(SkydiveAction.self, from: data), action)
            } else {
                XCTAssertThrowsError(try JSONDecoder().decode(SkydiveAction.self, from: data))
            }
        }
    }

    func testContinuousDragIsValidatedOnBothSidesAndNeverForwardedAsNativeArguments() throws {
        let catalog = Data(
            #"""
            [{"name":"desktop_drag","description":"drag","inputSchema":{"type":"object","properties":{
            "from_xy":{"type":"string"},"to_xy":{"type":"string"},"duration":{"type":"integer"}}}},
            {"name":"desktop_batch","description":"batch","inputSchema":{"type":"object","properties":{
            "commands_json":{"type":"string"}}}}]
            """#.utf8)
        let tools = try SkydiveTools(catalog: catalog, previewCoordinates: true)
        let mcp = try XCTUnwrap(tools.catalog)
        let payload = Data(
            #"{"paths":[[[3,5],[7,4],[20,11]],[[15,8],[18,11]]],"frame_id":"ee1234561234","duration":120}"#.utf8)
        let parsed = try tools.parse("desktop_drag", data: payload)
        XCTAssertEqual(parsed.frameID, "ee1234561234")
        let arguments = try XCTUnwrap(parsed.arguments)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: arguments) as? [String: Any])
        XCTAssertEqual(SkydiveDragPaths(fields)?.adaptive, true)
        fields["exact_duration"] = true
        let timed = try JSONSerialization.data(withJSONObject: fields)
        XCTAssertNotNil(try tools.parse("desktop_drag", data: timed).arguments)
        XCTAssertEqual(SkydiveDragPaths(fields)?.adaptive, false)
        XCTAssertTrue(mcp.acceptsAction("desktop_drag", arguments: arguments))
        XCTAssertFalse(mcp.accepts("desktop_drag", arguments: arguments))
        XCTAssertTrue(mcp.accepts("desktop_drag", arguments: Data(#"{"from_xy":"3,5","to_xy":"7,4"}"#.utf8)))
        XCTAssertThrowsError(
            try tools.parse(
                "desktop_batch",
                data: Data(#"{"commands_json":[{"command":"drag","args":{"paths":[[[3,5],[7,4]]]}}]}"#.utf8)))
        for bad in [
            #"{"paths":[]}"#, #"{"paths":[[[1,2]]]}"#, #"{"paths":[[[1,2],[0,false]]]}"#,
            #"{"paths":[[[1,2],[0,1,2]]]}"#, #"{"paths":[[[1,2],[0,1]]],"from_xy":"4,5"}"#,
            #"{"paths":[[[1,2],[0,1]]],"duration":-10}"#,
            #"{"paths":[[[1,2],[0,1]]],"exact_duration":true}"#,
            #"{"paths":[[[1,2],[0,1]]],"duration":120,"exact_duration":1}"#,
        ] {
            XCTAssertThrowsError(try tools.parse("desktop_drag", data: Data(bad.utf8)))
        }
    }

    func testNativeBatchSchemaAndWireFormat() throws {
        typealias Object = [String: Any]
        let tools = try batchTools()
        func parameter(_ data: Data) throws -> Object {
            let definitions = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [Object])
            let functions = definitions.compactMap { $0["function"] as? Object }
            let batch = try XCTUnwrap(functions.first { $0["name"] as? String == "desktop_batch" })
            let parameters = try XCTUnwrap(batch["parameters"] as? Object)
            let properties = try XCTUnwrap(parameters["properties"] as? [String: Object])
            return try XCTUnwrap(properties["commands_json"])
        }
        let commands = try parameter(tools.plannerDefinitions)
        XCTAssertEqual(commands["type"] as? String, "array")
        let entry = try XCTUnwrap(commands["items"] as? Object)
        XCTAssertEqual(entry["type"] as? String, "array")
        let help = try XCTUnwrap(commands["description"] as? String)
        XCTAssertTrue(help.contains("mouse-move(xy)") && help.contains("list-windows"))
        XCTAssertFalse(help.contains("screenshot") || help.contains("permissions") || help.contains("session"))

        let steps = #"[{"command":"list-windows"},{"command":"mouse-move","args":{"xy":"7,11"}}]"#
        let input = Data(#"{"commands_json":\#(steps),"stop_on_error":true}"#.utf8)
        let action = try tools.parse("desktop_batch", data: input)
        let wire = try XCTUnwrap(action.arguments)
        XCTAssertEqual(action.target, "desktop_batch")
        XCTAssertTrue(try XCTUnwrap(tools.catalog).accepts("desktop_batch", arguments: wire))
        let outer = try XCTUnwrap(try JSONSerialization.jsonObject(with: wire) as? Object)
        XCTAssertEqual(outer["stop_on_error"] as? Bool, true)
        let raw = try XCTUnwrap(outer["commands_json"] as? String)
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? NSArray,
            try JSONSerialization.jsonObject(with: Data(steps.utf8)) as? NSArray)
        XCTAssertEqual(try tools.parse("desktop_batch", data: wire).arguments, wire)
        let compact = Data(#"{"commands_json":[["list-windows"],["mouse-move","7,11"]],"stop_on_error":true}"#.utf8)
        XCTAssertLessThan(compact.count, input.count)
        XCTAssertEqual(try tools.parse("desktop_batch", data: compact).arguments, wire)
        XCTAssertFalse(try XCTUnwrap(tools.catalog).accepts("desktop_batch", arguments: compact))
    }

    func testCompactStepsUseCatalogFieldsAndCannotBypassNativeValidation() throws {
        let catalog = Data(
            #"""
            [{"name":"desktop_batch","description":"batch","inputSchema":{"type":"object","properties":{
                "commands_json":{"type":"string"}},"required":["commands_json"]}},
             {"name":"desktop_type","description":"edit","inputSchema":{"type":"object","properties":{
                "ref_id":{"type":"string"},"text":{"type":"string"}},"required":["ref_id"]}},
             {"name":"desktop_select","description":"select","inputSchema":{"type":"object","properties":{
                "value":{"type":"string"},"ref_id":{"type":"string"}},"required":["ref_id","value"]}}]
            """#.utf8)
        let tools = try SkydiveTools(catalog: catalog)
        let steps = Data(#"{"commands_json":[["type","@a:e1","💬\n\"literal\""],["select","@a:e2",""] ]}"#.utf8)
        let native = Data(
            #"""
            {"commands_json":[{"command":"type","args":{"ref_id":"@a:e1","text":"💬\n\"literal\""}},
              {"command":"select","args":{"ref_id":"@a:e2","value":""}}]}
            """#.utf8)
        XCTAssertEqual(
            try tools.parse("desktop_batch", data: steps).arguments,
            try tools.parse("desktop_batch", data: native).arguments)
        let bare = Data(#"{"commands_json":[["type","a:e1","a:e1"],["select","a:e2","e1"]]}"#.utf8)
        let expected = Data(#"{"commands_json":[["type","@a:e1","a:e1"],["select","a:e2","e1"]]}"#.utf8)
        XCTAssertEqual(
            try tools.parse("desktop_batch", data: bare, references: ["@a:e1", "@b:e2"]).arguments,
            try tools.parse("desktop_batch", data: expected).arguments)
        for invalid in [
            #"["type","@a:e1"]"#, #"["type","@a:e1",true]"#, #"["type",{"ref_id":"@a:e1"},"more"]"#,
            #"["select","@a:e1",{}]"#, #"["type",{"ref_id":"@a:e1","other":"private"}]"#,
            #"["screenshot"]"#, #"["unknown"]"#, #"["batch"]"#, #"[]"#,
        ] {
            let input = Data(#"{"commands_json":[\#(invalid)]}"#.utf8)
            XCTAssertThrowsError(try tools.parse("desktop_batch", data: input))
            XCTAssertFalse(tools.rejection("desktop_batch", data: input).contains("private"))
        }
    }

    func testBatchDiagnosticsUseOnlyKnownFieldsAndOriginalIndices() throws {
        let tools = try batchTools(previewCoordinates: true)
        for (invalid, expected) in [
            (#"{"command":"mouse-move","args":{"xy":123}}"#, "xy requires type string"),
            (#"{"command":"mouse-move","args":{"private":"secret"}}"#, "Missing xy"),
            (#"{"command":"mouse-move","args":{"xy":"1,2","private":"secret"}}"#, "Allowed: xy"),
            (#"{"command":"desktop_mouse_move"}"#, "without desktop_"),
            (#"{"command":"mouse-move","xy":"secret"}"#, "inside args"),
        ] {
            let steps = #"[{"command":"list-windows"},\#(invalid)]"#
            let string = try JSONSerialization.data(withJSONObject: ["commands_json": steps])
            let array = Data(#"{"commands_json":\#(steps),"frame_id":"ab0011223344"}"#.utf8)
            for data in [array, string] {
                XCTAssertThrowsError(try tools.parse("desktop_batch", data: data))
                let error = tools.rejection("desktop_batch", data: data)
                XCTAssertTrue(error.contains("commands_json[1]") && error.contains(expected), error)
                XCTAssertFalse(error.contains("private") || error.contains("secret") || error.contains("ab0011223344"))
            }
        }
    }

    func testBatchRejectsInvalidStepsInBothRepresentations() throws {
        let tools = try batchTools()
        let invalidSteps: [String] = [
            "[]", #"[{"command":"batch"}]"#, #"[{"command":"screenshot"}]"#, #"[{"command":"unknown"}]"#,
            #"[{"command":"session-start"}]"#, #"[{"command":"list-windows","session":"other"}]"#,
            #"[{"command":"mouse-move","args":{"xy":false}}]"#, #"[{"command":"mouse-move"}]"#,
            #"[{"command":"list-windows","args":{"screenshots":true}}]"#,
            "[" + Array(repeating: #"{"command":"list-windows"}"#, count: 65).joined(separator: ",") + "]",
            "[" + Array(repeating: #"["list-windows"]"#, count: 65).joined(separator: ",") + "]",
        ]
        for value in invalidSteps {
            let structured = Data(#"{"commands_json":\#(value)}"#.utf8)
            let string = try JSONSerialization.data(withJSONObject: ["commands_json": value])
            XCTAssertThrowsError(try tools.parse("desktop_batch", data: structured))
            XCTAssertThrowsError(try tools.parse("desktop_batch", data: string))
        }
        let escaped = String(repeating: #"\\"#, count: 5000)
        let data = Data(#"{"commands_json":[{"command":"mouse-move","args":{"xy":"\#(escaped)"}}]}"#.utf8)
        XCTAssertLessThan(data.count, 16_384)
        XCTAssertThrowsError(try tools.parse("desktop_batch", data: data))
        let compact = Data(#"{"commands_json":[["mouse-move","\#(escaped)"]]}"#.utf8)
        XCTAssertLessThan(compact.count, 16_384)
        XCTAssertThrowsError(try tools.parse("desktop_batch", data: compact))
    }

    func testReasoningEffortDefaultsToNoneAndRejectsUnsupportedValues() throws {
        let id = UUID()
        let decoder = JSONDecoder()
        let prepare = try JSONEncoder().encode(SkydiveRequest.prepare(id))
        let start = try JSONEncoder().encode(SkydiveRequest.start(id))
        guard
            case .prepare(_, _, false, false, .none, nil, nil) = try decoder.decode(SkydiveRequest.self, from: prepare),
            case .start(_, _, false, false, false, .none, nil, nil, nil, nil) = try decoder.decode(
                SkydiveRequest.self, from: start)
        else { return XCTFail("Default effort must be none, without any implicit screenshot sharing.") }
        let unknown = Data(#"{"prepare":{"_0":"\#(id)","effort":"unknown"}}"#.utf8)
        XCTAssertThrowsError(try decoder.decode(SkydiveRequest.self, from: unknown))
        XCTAssertEqual(SkydiveReasoningEffort.allCases.map(\.rawValue), ["none", "low", "medium", "high", "xhigh"])
    }

    func testNoneIsAvailableForTerraEvenWithTheBundledLegacyCatalog() {
        func levels(_ model: String, _ efforts: [String]?) -> [SkydiveReasoningEffort] {
            SkydiveReasoningEffort.available(for: .init(id: model, name: model, efforts: efforts))
        }
        XCTAssertEqual(levels("gpt-6.1-terra", ["low", "high"]), [.none, .low, .high])
        XCTAssertEqual(levels("other", ["low", "high"]), [.low, .high])
        XCTAssertEqual(levels("other", ["low", "none"]), [.none, .low])
        XCTAssertEqual(levels("gpt-6.1-terra", nil), [])
    }

    func testOldLocalOnlyRequestsCannotStartACodexSession() {
        let id = UUID()
        let decoder = JSONDecoder()
        for wire in [
            #"{"prepare":{"_0":"\#(id)","codex":false}}"#,
            #"{"start":{"_0":"\#(id)","codex":false,"chinese":true,"visionLimit":256}}"#,
            #"{"vision":{"_0":"\#(id)","limit":256}}"#,
        ] {
            XCTAssertThrowsError(try decoder.decode(SkydiveRequest.self, from: Data(wire.utf8)))
        }
    }

    func testDesktopActionsRejectLegacyKindsAndNonMCPNames() throws {
        let decoder = JSONDecoder()
        for payload in [
            #"{"kind":"command","target":"desktop_click"}"#,
            #"{"kind":null,"target":"desktop_click"}"#,
            #"{"target":"command"}"#,
            #"{"target":"desktop_click --app"}"#,
        ] {
            XCTAssertThrowsError(try decoder.decode(SkydiveAction.self, from: Data(payload.utf8))) {
                XCTAssertTrue($0 is DecodingError)
            }
        }
        var action = SkydiveAction(
            target: "desktop_mouse_click", arguments: Data(#"{"xy":"80,101"}"#.utf8), focusID: UUID())
        action.frameID = "ab0011223344"
        action.prefersWorkspace = true
        let encoded = try JSONEncoder().encode(action)
        XCTAssertEqual(try decoder.decode(SkydiveAction.self, from: encoded), action)
    }

    func testSkydiveWireIsClosedAndRoundTripsBothWays() throws {
        let session = UUID()
        let turn = UUID()
        let call = UUID()
        let requests: [SkydiveRequest] = [
            .prepare(session), .start(session),
            .prepare(session, effort: .high, model: "another-model", fast: false),
            .start(session, screenshots: true, codexVision: true, windowLabels: true, effort: .xhigh),
            .vision(session, screenshots: true), .vision(session, screenshots: false),
            .context(session, epoch: 0, value: .init(id: turn, app: "Example", focus: "textfield", controls: ["File"])),
            .audio(session, epoch: 0, pcm: Data([1, 4, 7, 8])), .cancel(session, epoch: 1),
            .restartSpeech(session, epoch: 1),
            .reply(session, command: turn, call: call, result: .verified("Notes")),
            .reply(session, command: turn, call: call, result: .focusOnly("Focus requested")),
            .reply(session, command: turn, call: call, result: .partialInput(confirmed: 3, requested: 5)),
            .reply(session, command: turn, call: call, result: .partialGesture(completed: 1, started: 2, total: 3)),
            .reply(session, command: turn, call: call, result: .interruptedBatch(completed: 1, total: 3)),
            .reply(session, command: turn, call: call, result: .inputObserved("@abc:e2 textfield")),
            .reply(session, command: turn, call: call, result: .delivered("Dispatched")),
            .reply(session, command: turn, call: call, result: .retryableObservation("No match")),
            .stop(session), .release,
        ]
        let events: [SkydiveEvent] = [
            .codexIssue(session, issue: .installation), .waitingForSpeech(session, command: turn),
            .waitingForSpeech(session, command: turn, message: true),
            .prepared(session, ready: true), .listening(session, epoch: 0),
            .audioProgress(session, epoch: 0), .transcribing(session, epoch: 0, text: "Draft"),
            .transcribed(session, epoch: 0, text: "Final"), .speechMissed(session, epoch: 0),
            .thinking(session, command: turn, text: "Reviewing visible changes"),
            .began(session, epoch: 0, command: turn), .busy(session, epoch: 0),
            .began(session, epoch: 1, command: turn, continuing: UUID()),
            .perform(session, command: turn, call: call, action: .init(target: "desktop_snapshot")),
            .perform(
                session, command: turn, call: call,
                action: .init(target: "desktop_snapshot", continuousID: UUID())),
            .result(session, command: turn, text: "Finished"), .stopped(session, reason: .codex),
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for request in requests {
            let wire = try encoder.encode(AppMessage.skydive(request))
            XCTAssertEqual(try encoder.encode(JSONDecoder().decode(AppMessage.self, from: wire)), wire)
        }
        for event in events {
            let wire = try encoder.encode(CoreMessage.skydive(event))
            XCTAssertEqual(try encoder.encode(JSONDecoder().decode(CoreMessage.self, from: wire)), wire)
        }
    }
}
