import Foundation
import XCTest

@testable import OpenHootTelemetry

final class TelemetryCatalogTests: XCTestCase {
    private var catalog: [String: Any] = [:]
    private var shared: [String: Any] = [:]

    override func setUpWithError() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("telemetry-catalog.json")
        shared = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        catalog = try XCTUnwrap(shared["catalog"] as? [String: Any])
    }

    private func literal(_ value: Any) -> TelemetryLiteral? {
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return .flag(number.boolValue)
        }
        return (value as? String).map(TelemetryLiteral.text)
    }

    private func type(_ spec: Any) throws -> TelemetryType {
        if let name = spec as? String { return .named(name) }
        let values = try XCTUnwrap((spec as? [String: Any])?["enum"] as? [Any])
        return .oneOf(try values.map { try XCTUnwrap(literal($0)) })
    }

    private func types(_ specs: Any?) throws -> [String: TelemetryType] {
        let object = try XCTUnwrap(specs as? [String: Any])
        return try object.mapValues { try type($0) }
    }

    func testNamedTypesEqualTheSharedCatalog() throws {
        let declared = try XCTUnwrap(catalog["types"] as? [String: [String: Any]])
        XCTAssertEqual(Set(declared.keys), Set(TelemetryCatalog.types.keys))
        for (name, spec) in declared {
            let kind: TelemetryKind
            switch spec["kind"] as? String {
            case "bool": kind = .bool
            case "integer":
                XCTAssertEqual(spec["minimum"] as? Int, 0, name)
                kind = .integer
            case "number":
                XCTAssertEqual(spec["minimum"] as? Int, 0, name)
                kind = .number
            case "string":
                kind = .text(
                    pattern: try XCTUnwrap(spec["pattern"] as? String),
                    lowercase: spec["lowercase"] as? Bool ?? false,
                    maxLength: spec["maxLength"] as? Int)
            case "enum":
                kind = .oneOf(
                    try XCTUnwrap(spec["values"] as? [Any]).map { try XCTUnwrap(literal($0)) })
            case "error_code": kind = .errorCode
            case "call_stack":
                kind = .callStack(
                    maxFrames: try XCTUnwrap(spec["maxFrames"] as? Int),
                    binaryName: try XCTUnwrap(spec["binaryName"] as? String))
            default:
                XCTFail("Unknown kind of \(name)")
                continue
            }
            XCTAssertEqual(TelemetryCatalog.types[name], kind, name)
        }
        let request = try XCTUnwrap(catalog["request"] as? [String: Int])
        XCTAssertEqual(request["maxRecords"], TelemetryCatalog.maxRecords)
        XCTAssertEqual(request["maxBytes"], TelemetryCatalog.maxBytes)
        XCTAssertEqual(catalog["unregistered"] as? String, TelemetryCatalog.unregistered)
    }

    func testEveryLogEventEqualsItsCatalogEntry() throws {
        let logs = try XCTUnwrap(catalog["logs"] as? [String: Any])
        XCTAssertEqual(try types(logs["common"]), TelemetryCatalog.commonLogAttributes)
        let events = try XCTUnwrap(logs["events"] as? [String: [String: Any]])
        XCTAssertEqual(Set(LogEvent.all.map(\.name)).count, LogEvent.all.count)
        for event in LogEvent.all {
            let entry = try XCTUnwrap(events[event.name], "\(event.name) is not in the catalog")
            XCTAssertEqual(try types(entry["attrs"]), event.attributes, event.name)
            XCTAssertEqual(
                Set(try XCTUnwrap(entry["process"] as? [String])),
                Set(event.processes.map(\.rawValue)), event.name)
            XCTAssertEqual(
                Set(try XCTUnwrap(entry["levels"] as? [String])), Set(event.levels.map(\.rawValue)),
                event.name)
            XCTAssertTrue(event.levels.contains(event.level), event.name)
            XCTAssertEqual(entry["anonymous"] as? Bool, event.anonymous, event.name)
        }
    }

    func testLogErrorCodesAreRegistered() throws {
        let codes = Set(try XCTUnwrap(catalog["errorCodes"] as? [String]))
        let missing = TelemetryCode.registered.map(\.rawValue).filter { !codes.contains($0) }
        XCTAssertEqual(missing, [], "Register these codes in the shared catalog first")
    }

    func testLocalLogValueSamples() throws {
        let samples = try XCTUnwrap(shared["values"] as? [[String: Any]])
        var checked = 0
        for sample in samples {
            let spec = try type(try XCTUnwrap(sample["type"]))
            let input: LogValue
            switch sample["input"] {
            case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
                input = .bool(number.boolValue)
            case let number as NSNumber where CFNumberIsFloatType(number):
                input = .double(number.doubleValue)
            case let number as NSNumber: input = .int(number.intValue)
            case let text as String: input = .token(text)
            case let frames as [Any]:
                // `app.crash_reported` call stacks, the only structured value.
                input = .frames(
                    try frames.map { item in
                        let frame = try XCTUnwrap(item as? [String: Any])
                        return CallFrame(
                            binaryName: frame["binary_name"] as? String,
                            binaryUUID: frame["binary_uuid"] as? String,
                            offset: frame["offset"] as? Int)
                    })
            default:
                XCTFail("Unexpected sample \(sample)")
                continue
            }
            let output = TelemetryCatalog.value(spec, input)
            let expected = try XCTUnwrap(sample["output"])
            if spec == .errorCode, let code = expected as? String,
                code != TelemetryCatalog.unregistered,
                !TelemetryCode.registered.contains(TelemetryCode(rawValue: code))
            {
                continue  // A catalog code this build never writes.
            }
            XCTAssertEqual(
                output as? NSObject, expected as? NSObject, "\(sample["type"]!) \(sample["input"]!)")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 30)
    }

    func testPatternsMatchWholeValuesOnly() {
        XCTAssertEqual(TelemetryCatalog.text(.named("task_id"), "t1a2b3c4d") as? String, "t1a2b3c4d")
        XCTAssertEqual(
            TelemetryCatalog.text(.named("task_id"), "t1a2b3c4d\n") as? String, "UNREGISTERED")
        XCTAssertEqual(
            TelemetryCatalog.text(.uuid, "8F1C2B7A-3D4E-4F50-9A6B-7C8D9E0F1A2B") as? String,
            "8f1c2b7a-3d4e-4f50-9a6b-7c8d9e0f1a2b")
        XCTAssertTrue(TelemetryCatalog.text(.uuid, nil) is NSNull)
    }
}
