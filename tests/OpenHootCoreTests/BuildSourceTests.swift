import Foundation
import OpenHootApplication
import OpenHootConfiguration
import OpenHootContracts
import XCTest

final class BuildSourceTests: XCTestCase {
    @MainActor
    func testCoreReportsTheProductSuppliedByItsEntrypoint() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "openhoot-platform-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        for platform in [RuntimePlatform.desktop, .website] {
            let info = RuntimeInfo(
                environment: .preview, platform: platform, os: .macos, arch: .arm64, build: nil)
            let core = try CoreEngine(
                config: Configuration(environment: ["OPENHOOT_HOME": home.path]), runtimeInfo: info)
            for data in [core.healthSnapshot(), core.traceSnapshot()] {
                let value = try JSONSerialization.jsonObject(with: data) as! [String: Any]
                let runtime = value["runtimeInfo"] as! [String: Any]
                XCTAssertEqual(runtime["platform"] as? String, platform.rawValue)
                XCTAssertEqual(runtime["os"] as? String, "macos")
                XCTAssertEqual(runtime["environment"] as? String, "preview")
            }
            await core.shutdown()
        }
    }

    private var fixtureURL: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("build-source-cases.json")
    }

    func testSharedWireCasesAndExplicitNullRoundTrips() throws {
        let cases =
            try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as! [[String: Any]]
        for item in cases {
            let value = item["value"] as! [String: Any]
            let data = try JSONSerialization.data(withJSONObject: value)
            do {
                let encoded: Data
                if item["kind"] as? String == "build" {
                    encoded = try JSONEncoder().encode(
                        JSONDecoder().decode(BuildInfo.self, from: data))
                } else {
                    encoded = try JSONEncoder().encode(
                        JSONDecoder().decode(SourceSnapshot.self, from: data))
                }
                XCTAssertEqual(item["valid"] as? Bool, true, item["name"] as! String)
                let roundTrip = try JSONSerialization.jsonObject(with: encoded) as! NSDictionary
                XCTAssertEqual(roundTrip, value as NSDictionary)
            } catch {
                XCTAssertEqual(item["valid"] as? Bool, false, "\(item["name"]!): \(error)")
            }
        }
    }

    func testRelocatedAppAndHelperUseTheSameManifest() throws {
        let cases =
            try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as! [[String: Any]]
        let data = try JSONSerialization.data(withJSONObject: cases[0]["value"]!)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "openhoot-build-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Moved application/OpenHoot.app/Contents")
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        try data.write(to: app.appendingPathComponent("Resources/build-info.json"))
        let desktop = try RuntimeMetadata.readBuild(
            executable: app.appendingPathComponent("MacOS/OpenHoot"))
        let helper = try RuntimeMetadata.readBuild(
            executable: app.appendingPathComponent("MacOS/OpenHootCore"))
        XCTAssertEqual(desktop, helper)
        let runtime = RuntimeMetadata.info(
            platform: .desktop, build: desktop, environment: ["OPENHOOT_ENV": "preview"])
        XCTAssertEqual(runtime?.environment, .preview)
        XCTAssertEqual(runtime?.build, desktop)
        XCTAssertNil(
            RuntimeMetadata.info(
                platform: .desktop, build: helper, environment: ["OPENHOOT_ENV": "invalid"]))
        try data.write(to: root.appendingPathComponent("OpenHootCore.build-info.json"))
        XCTAssertEqual(
            try RuntimeMetadata.readBuild(executable: root.appendingPathComponent("OpenHootCore")),
            helper)
        try Data("{}".utf8).write(to: app.appendingPathComponent("Resources/build-info.json"))
        XCTAssertThrowsError(
            try RuntimeMetadata.readBuild(executable: app.appendingPathComponent("MacOS/OpenHootCore"))
        )
    }
}
