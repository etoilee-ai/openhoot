import AppKit
import Testing

@testable import OpenHootDesktop

@MainActor
struct DictationContextReaderTests {
    private typealias Reader = DictationContextReader

    private let window = CGRect(x: -1_100, y: 80, width: 1_000, height: 600)
    private let editor = CGRect(x: -800, y: 550, width: 600, height: 80)

    private func target() throws -> Reader.Target {
        let field = TextInsertion.FocusedField(pid: 99, secure: true)
        let origin = CaptureOrigin(pid: 99, field: Task { field })
        let layout = try #require(Reader.Layout(pid: 99, window: window, editor: editor))
        return Reader.Target(origin: origin, layout: layout)
    }

    @Test func unclassifiedOrSensitiveFocusCannotRetargetToANewEditor() async {
        for privacy in [FieldPrivacy.unknown, .sensitive] {
            let field = TextInsertion.FocusedField(
                pid: 99, secure: false,
                initial: { AXUIElementCreateApplication($0) },
                read: { _ in
                    Issue.record("Do not look for a replacement editor.")
                    return nil
                },
                classify: { _ in .init(privacy: privacy, isWebArea: privacy == .unknown) })
            let origin = CaptureOrigin(pid: 99, field: Task { field })
            guard case .rejected(.focusUnverified) = await Reader.layout(for: origin) else {
                Issue.record("An unverified field cannot supply a layout.")
                continue
            }
        }
    }

    @Test func wholeWindowIsBoundToTheFrontOwnerAndWindowNumber() throws {
        func info(_ pid: pid_t, _ id: CGWindowID, layer: Int = 0) -> [String: Any] {
            [
                kCGWindowLayer as String: layer, kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid,
                kCGWindowBounds as String: window.dictionaryRepresentation,
            ]
        }
        let windows = [info(4, 6, layer: 3), info(8, 9), info(7, 10)]
        let front = try #require(Reader.frontWindow(in: windows, pid: 8, unknownFocus: true))
        #expect(front.region == window && front.windowID == 9 && front.unknownFocus)
        #expect(Reader.frontWindow(in: windows, pid: 7, unknownFocus: true) == nil)
        let other = try #require(Reader.frontWindow(in: [info(8, 11)], pid: 8, unknownFocus: true))
        #expect(!front.sameWindow(as: other))
        #expect(Reader.frontWindow(in: [info(8, 0)], pid: 8, unknownFocus: false) == nil)
        #expect(Reader.frontWindow(in: [], pid: 8, unknownFocus: false) == nil)
    }

    @Test func unknownWindowFocusDoesNotAuthorizeSavedWordsOrAllowSecureInput() async {
        let field = TextInsertion.FocusedField(
            pid: 123, secure: false, initial: { _ in nil }, read: { _ in nil },
            classify: { _ in .init(privacy: .unknown) })
        #expect(await field.sameWindowFocus(allowUnknown: true))
        #expect(await !field.sameWindowFocus(allowUnknown: false))
        #expect(await !field.stillCurrent())
        let secure = TextInsertion.FocusedField(pid: 123, secure: true)
        #expect(await !secure.sameWindowFocus(allowUnknown: true))
        let changed = TextInsertion.FocusedField(
            pid: 123, secure: false, initial: { _ in nil }, read: { AXUIElementCreateApplication($0) },
            classify: { _ in .init(privacy: .unknown) })
        #expect(await !changed.sameWindowFocus(allowUnknown: true))
    }

    @Test(arguments: [
        DictationContextReader.Failure.axUnavailable, .windowUnavailable, .geometryChanged, .noLines, .captureFailed,
        .recognitionFailed,
    ])
    func recapturesOnlyTheOriginalWindowAfterATransientFailure(_ failure: DictationContextReader.Failure) async throws {
        let origin = try target().origin
        let original = try #require(Reader.Layout(pid: 99, window: window, id: 28, unknownFocus: false))
        let moved = try #require(
            Reader.Layout(pid: 99, window: window.offsetBy(dx: 4, dy: 0), id: 28, unknownFocus: false))
        let trace = ContextTrace()
        let frame = Reader.WindowFrame()
        var attempts = 0
        var captures = 0
        let result = await Reader.readWindow(
            origin: origin, original: original, frame: frame, trace: trace,
            measure: {
                if captures == 1 && failure == .geometryChanged { return .found(moved) }
                if captures == 1 && attempts == 0 && (failure == .axUnavailable || failure == .windowUnavailable) {
                    return .rejected(failure)
                }
                return .found(captures == 2 && failure == .geometryChanged ? moved : original)
            },
            retry: {
                #expect(!frame.captured)
                attempts += 1
            },
            capture: { target in
                captures += 1
                #expect(target.layout.windowID == 28)
                frame.captured = true
                if captures == 2 { return ["Fresh Example"] }
                if failure == .captureFailed || failure == .recognitionFailed { throw failure }
                return failure == .noLines ? [] : ["Discarded Example"]
            })
        let snapshot = try result.get()
        #expect(snapshot.lines == ["Fresh Example"] && captures == 2 && attempts == 1)
        #expect(trace.entry.scanEnd == "windowOCR" && trace.entry.windowAttempts == 2)
        #expect(trace.entry.recognizedLines == 1 && trace.entry.windowFailure?.hasSuffix(failure.rawValue) == true)
    }

    @Test(arguments: [
        DictationContextReader.Failure.focusUnverified, .inactive, .windowChanged, .permissionDenied, .secureInput,
        .cancelled,
    ])
    func discardsUnverifiedWindowTextWithoutRetry(_ reason: DictationContextReader.Failure) async throws {
        let origin = try target().origin
        let original = try #require(Reader.Layout(pid: 99, window: window, id: 28, unknownFocus: false))
        let other = try #require(Reader.Layout(pid: 99, window: window, id: 29, unknownFocus: false))
        var captured = false
        let trace = ContextTrace()
        let result = await Reader.readWindow(
            origin: origin, original: original, frame: .init(), trace: trace,
            measure: {
                if !captured { return .found(original) }
                return reason == .windowChanged ? .found(other) : .rejected(reason)
            }, retry: { Issue.record("No retry on an unsafe target") },
            capture: { _ in
                captured = true
                return ["Old Window"]
            })
        guard case .failure(let failure) = result else {
            Issue.record("Used an obsolete frame")
            return
        }
        #expect(failure == reason && trace.entry.scanEnd == reason.rawValue)
        #expect(trace.entry.windowFailure == "after." + reason.rawValue)
    }

    @Test func onlyTheSystemAlertCanInterruptAnActiveWindowRead() {
        let id = "com.apple.UserNotificationCenter"
        let path = "/System/Library/CoreServices/UserNotificationCenter.app/Contents/MacOS/UserNotificationCenter"
        #expect(Reader.windowActivityFailure(pid: 99, frontPID: 99, bundleID: nil, executable: nil) == nil)
        #expect(Reader.windowActivityFailure(pid: 99, frontPID: 7, bundleID: id, executable: path) == .systemAlert)
        #expect(Reader.windowActivityFailure(pid: 99, frontPID: 7, bundleID: id, executable: "/tmp/app") == .inactive)
        #expect(Reader.windowActivityFailure(pid: 99, frontPID: 7, bundleID: "other", executable: path) == .inactive)
        #expect(Reader.windowActivityFailure(pid: 99, frontPID: nil, bundleID: nil, executable: nil) == .inactive)
    }

    @Test(arguments: ["return", "settle", "stop", "switch", "window", "field", "secure", "permission", "timeout"])
    func aSystemAlertCanOnlyResumeDuringRecordingInTheSameEditor(_ scenario: String) async throws {
        let origin = try target().origin
        let original = try #require(Reader.Layout(pid: 99, window: window, id: 28, unknownFocus: false))
        let other = try #require(Reader.Layout(pid: 99, window: window, id: 29, unknownFocus: false))
        let frame = Reader.WindowFrame()
        let trace = ContextTrace()
        var reads = 0
        var elapsed = 0
        let result = await Reader.readWindow(
            origin: origin, original: original, frame: frame, trace: trace,
            measure: {
                if reads == 0 { return .found(original) }
                if elapsed < 1_410 || scenario == "timeout" { return .rejected(.systemAlert) }
                switch scenario {
                case "settle" where elapsed == 1_440: return .rejected(.windowUnavailable)
                case "settle" where elapsed == 1_560: return .rejected(.axUnavailable)
                case "switch": return .rejected(.inactive)
                case "window": return .found(other)
                case "field": return .rejected(.focusUnverified)
                case "secure": return .rejected(.secureInput)
                case "permission": return .rejected(.permissionDenied)
                default: return .found(original)
                }
            },
            retry: {
                #expect(!frame.captured)
                elapsed += 120
                if scenario == "stop" && elapsed >= 360 { frame.sealed = true }
            },
            capture: { target in
                reads += 1
                #expect(target.layout == original)
                frame.captured = true
                return reads == 1 ? Array(repeating: "Discarded", count: 105) : ["Fresh contributor names"]
            })
        if scenario == "return" || scenario == "settle" {
            let snapshot = try result.get()
            #expect(snapshot.lines == ["Fresh contributor names"] && reads == 2)
            #expect(elapsed == (scenario == "return" ? 1_440 : 1_680))
            #expect(trace.entry.windowFailure == "after.systemAlert" && trace.entry.scanEnd == "windowOCR")
        } else {
            guard case .failure = result else {
                Issue.record("Stale text escaped the interruption")
                return
            }
            #expect(reads == 1 && elapsed <= 2_400)
            if scenario == "stop" { #expect(elapsed == 360) }
        }
    }

    @Test(arguments: ["stop", "differentWindow", "timeout"])
    func noLateOrUnboundedWindowRecapture(_ event: String) async throws {
        let origin = try target().origin
        let original = try #require(Reader.Layout(pid: 99, window: window, id: 28, unknownFocus: false))
        let other = try #require(Reader.Layout(pid: 99, window: window, id: 29, unknownFocus: false))
        let frame = Reader.WindowFrame()
        var captures = 0
        var retries = 0
        let result = await Reader.readWindow(
            origin: origin, original: original, frame: frame, trace: nil,
            measure: { .found(retries > 0 && event == "differentWindow" ? other : original) },
            retry: {
                retries += 1
                frame.sealed = event == "stop"
            },
            capture: { _ in
                captures += 1
                return []
            })
        #expect(retries == 1 && captures == (event == "timeout" ? 2 : 1))
        guard case .failure(let reason) = result else {
            Issue.record("Unexpected frame")
            return
        }
        let expected: Reader.Failure =
            event == "stop" ? .cancelled : event == "differentWindow" ? .windowChanged : .noLines
        #expect(reason == expected)
    }

    @Test func readsOnlyAboveTheEditorAndWithinItsColumn() throws {
        let layout = try target().layout
        #expect(layout.region == CGRect(x: -800, y: 140, width: 600, height: 406))
        #expect(!layout.region.intersects(editor))
        #expect(layout.matches(windowFrame: window))
        #expect(!layout.matches(windowFrame: window.offsetBy(dx: 2, dy: 0)))
        #expect(!layout.matches(windowFrame: window.insetBy(dx: 0, dy: 2)))
        let large = try #require(
            Reader.Layout(pid: 99, window: window, editor: CGRect(x: -1_100, y: 180, width: 1_000, height: 48)))
        #expect(large.region == CGRect(x: -1_100, y: 140, width: 1_000, height: 36))
    }

    @Test func refusesMissingGeometryToolbarsAndDocumentSizedEditors() {
        for box in [
            CGRect.zero, CGRect.infinite, window, editor.offsetBy(dx: 200, dy: 0),
            CGRect(x: -800, y: 110, width: 300, height: 30),
            CGRect(x: -800, y: 210, width: 8, height: 20),
        ] {
            #expect(Reader.Layout(pid: 99, window: window, editor: box) == nil)
        }
        #expect(Reader.Layout(pid: 99, window: .infinite, editor: editor) == nil)
        #expect(Reader.Layout(pid: 0, window: window, editor: editor) == nil)
    }

    @Test func supplementRejectsHiddenClippedOrOutOfColumnLabels() throws {
        let layout = try target().layout
        let box = CGRect(x: -740, y: 400, width: 400, height: 22)
        #expect(layout.containsLabel(box, clip: window, hidden: nil, visible: nil))
        #expect(!layout.containsLabel(box, clip: window, hidden: true, visible: nil))
        #expect(!layout.containsLabel(box, clip: window, hidden: nil, visible: false))
        #expect(!layout.containsLabel(box, clip: box.offsetBy(dx: 0, dy: 1), hidden: false, visible: true))
        #expect(!layout.containsLabel(box.offsetBy(dx: -90, dy: 0), clip: window, hidden: false, visible: true))
        #expect(!layout.containsLabel(editor, clip: window, hidden: false, visible: true))
    }

    @Test func deDuplicatesLinesAndBoundsTheLocalInputNearestFirst() {
        let result = VisibleBody.nearest([
            (105, "far away"), (320, "above\n closest  \n\n"), (300, "above"),
            (180, String(repeating: "x", count: 1_025)),
        ])
        #expect(result == ["closest", "above", String(repeating: "x", count: 1_025), "far away"])
        #expect(
            VisibleBody.nearest((0..<60).map { (CGFloat($0), String($0)) }) == (12..<60).reversed().map(String.init))
    }

    @Test func editorToolbarButtonsAreNotMistakenForEditableText() {
        for role in [kAXToolbarRole, kAXButtonRole, kAXMenuButtonRole] {
            #expect(!Reader.blocksRead(role: role, editable: true))
        }
        for role in [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"] {
            #expect(Reader.blocksRead(role: role, editable: false))
        }
        #expect(Reader.blocksRead(role: kAXGroupRole, editable: true))
        #expect(!Reader.blocksRead(role: kAXStaticTextRole, editable: false))
    }

    @Test func aBoundaryOrDeadlineKeepsOnlyAlreadyVerifiedLines() async throws {
        let navigation = Reader.scopeFor(role: kAXGroupRole, editable: false, subrole: "AXLandmarkNavigation")
        let toolbar = Reader.scopeFor(role: kAXToolbarRole, editable: false)
        #expect(navigation == .boundary)
        #expect(toolbar == .toolbar)
        for end in [navigation, toolbar, .expired] {
            let scan = try #require(Reader.Scan([(130, "Earlier"), (250, "Recent")], end: end))
            #expect(scan.partial)
            for current in [true, false] {
                let result = await Reader.collect(
                    target: try target(), valid: { current }, inspect: { scan.lines },
                    retry: { Issue.record("Partial reads should not retry.") }, mayCapture: { true },
                    recognize: {
                        Issue.record("Do not capture beyond the verified portion.")
                        return nil
                    })
                if current {
                    #expect(result?.source == .accessibility)
                    #expect(result?.lines == ["Recent", "Earlier"])
                } else {
                    #expect(result == nil)
                }
            }
        }
    }

    @Test func aVetoDiscardsPriorLinesAndAnIncompleteScanNeverAuthorizesOCR() async throws {
        for scope in [
            Reader.scopeFor(role: kAXTextAreaRole, editable: false, subrole: "AXSidebar"),
            Reader.scopeFor(role: kAXGroupRole, editable: true, subrole: "AXLandmarkNavigation"),
            Reader.scopeFor(role: kAXToolbarRole, editable: false, subrole: kAXSecureTextFieldSubrole),
        ] {
            #expect(scope == .unsafe)
            #expect(Reader.Scan([(120, "Recent")], end: scope) == nil)
        }
        #expect(Reader.Scan([], end: .body)?.lines == [])
        for end in [Reader.Scope.expired, .boundary, .toolbar, .unsafe] {
            let result = await Reader.collect(
                target: try target(), valid: { true },
                inspect: { Reader.Scan([(120, "  ")], end: end)?.lines },
                retry: { Issue.record("Only a fully checked empty area can retry.") }, mayCapture: { true },
                recognize: {
                    Issue.record("An incomplete scan must not authorize OCR.")
                    return nil
                })
            #expect(result == nil)
        }
    }

    @Test func retryAnEmptyTreeOnceAndSkipScreenCaptureWhenTextAppears() async throws {
        var calls = 0
        var retries = 0
        let result = await Reader.collect(
            target: try target(), valid: { true },
            inspect: {
                calls += 1
                return calls > 1 ? ["Sample"] : []
            },
            retry: { retries += 1 }, mayCapture: { false },
            recognize: {
                Issue.record("An accessible line does not need OCR.")
                return nil
            })
        #expect(result?.source == .accessibility)
        #expect(result?.lines == ["Sample"])
        #expect(calls == 2 && retries == 1)
    }

    @Test func anUnsafeReadDoesNotRetryOrUseOCR() async throws {
        let result = await Reader.collect(
            target: try target(), valid: { true }, inspect: { nil },
            retry: { Issue.record("Do not try again after an unsafe read.") }, mayCapture: { true },
            recognize: {
                Issue.record("A denied read must not fall back to OCR.")
                return nil
            })
        #expect(result == nil)
    }

    @Test func noOCRWithoutPermissionOrAfterFocusChanges() async throws {
        for initialPermission in [false, true] {
            var current = true
            let result = await Reader.collect(
                target: try target(), valid: { current }, inspect: { [] },
                retry: { current = !initialPermission }, mayCapture: { initialPermission },
                recognize: {
                    Issue.record("The read is no longer eligible.")
                    return nil
                })
            #expect(result == nil)
        }
    }

    @Test func discardRecognizedTextWhenPermissionOrFocusIsLost() async throws {
        for loss in ["permission", "focus", "none"] {
            var current = true
            var allowed = true
            let result = await Reader.collect(
                target: try target(), valid: { current }, inspect: { [] },
                retry: {}, mayCapture: { allowed },
                recognize: {
                    current = loss != "focus"
                    allowed = loss != "permission"
                    return ["Sample"]
                })
            if loss == "none" {
                #expect(result?.source == .ocr)
                #expect(result?.lines == ["Sample"])
            } else {
                #expect(result == nil)
            }
        }
    }

    @Test func recoveryReadsAgainAndReturnsOnlyFreshLines() async throws {
        let original = try target()
        let smaller = try #require(Reader.Layout(pid: 99, window: window, editor: editor.offsetBy(dx: 0, dy: -16)))
        for second in [Reader.Probe.found(smaller), .rejected(.axUnavailable)] {
            var probes = [Reader.Probe.found(original.layout), second, .found(smaller), .found(smaller)]
            var scans = 0
            var pauses = 0
            let result = await Reader.readBound(
                origin: original.origin, measure: { probes.removeFirst() },
                inspect: { _ in
                    scans += 1
                    return Reader.Scan([(190, scans == 1 ? "Stale" : "Fresh")], end: .body)
                }, retry: { pauses += 1 }, mayCapture: { false }, recognize: { _ in nil })
            #expect(result?.target.layout == smaller)
            #expect(result?.lines == ["Fresh"])
            #expect(scans == 2 && pauses == 1 && probes.isEmpty)
        }
    }

    @Test func missingAXRepliesAreDistinctFromSwitchingToAnotherField() async {
        for missing in [true, false] {
            let field = TextInsertion.FocusedField(
                pid: 99, secure: false, initial: { AXUIElementCreateApplication($0) },
                read: { _ in missing ? nil : AXUIElementCreateApplication(100) },
                classify: { _ in .init(privacy: .standard) })
            let failure = await Reader.layout(for: CaptureOrigin(pid: 99, field: Task { field }))
            guard case .rejected(let reason) = failure else {
                Issue.record("Unverified field accepted")
                return
            }
            #expect(reason == (missing ? .axUnavailable : .focusUnverified))
            #expect(await !field.stillCurrent())
        }
    }

    @Test func noRecoveryForUnsafeRegionsFocusLossOrReplacedWindows() async throws {
        let origin = try target().origin
        let bound = try #require(
            Reader.Layout(pid: 99, window: window, editor: editor, owner: AXUIElementCreateApplication(99)))
        let other = try #require(
            Reader.Layout(pid: 99, window: window, editor: editor, owner: AXUIElementCreateApplication(100)))
        for loss in [
            Reader.Probe.rejected(.inactive), .rejected(.secureInput), .rejected(.focusUnverified),
            .rejected(.unsafeRegion), .found(other),
        ] {
            var probes = [Reader.Probe.found(bound), loss]
            let result = await Reader.readBound(
                origin: origin, measure: { probes.removeFirst() },
                inspect: { _ in Reader.Scan([(190, "Drop")], end: .body) },
                retry: { Issue.record("Never follow a lost focus or an unsafe field.") },
                mayCapture: { false }, recognize: { _ in nil })
            #expect(result == nil)
        }
    }

    @Test func recoveryNeverExpandsTheOriginalColumnOrLoops() async throws {
        let original = try target()
        let wider = try #require(Reader.Layout(pid: 99, window: window, editor: editor.insetBy(dx: -10, dy: 0)))
        for next in [wider, original.layout] {
            var scans = 0
            var pauses = 0
            let result = await Reader.readBound(
                origin: original.origin,
                measure: { scans > pauses ? .rejected(.axUnavailable) : .found(pauses == 0 ? original.layout : next) },
                inspect: { _ in
                    scans += 1
                    return Reader.Scan([(190, "Drop")], end: .body)
                }, retry: { pauses += 1 }, mayCapture: { false }, recognize: { _ in nil })
            #expect(result == nil)
            #expect(pauses == 1)
            #expect(scans == (next == wider ? 1 : 2))
        }
    }

    @Test func cancelledRecoveryNeverStartsAnotherScan() async throws {
        let original = try target()
        let run = Task { @MainActor in
            var scans = 0
            let result = await Reader.readBound(
                origin: original.origin,
                measure: { scans == 0 ? .found(original.layout) : .rejected(.axUnavailable) },
                inspect: { _ in
                    scans += 1
                    return Reader.Scan([(190, "Drop")], end: .body)
                }, retry: { withUnsafeCurrentTask { $0?.cancel() } },
                mayCapture: { false }, recognize: { _ in nil })
            #expect(result == nil)
            #expect(scans == 1 && Task.isCancelled)
        }
        await run.value
    }
}
