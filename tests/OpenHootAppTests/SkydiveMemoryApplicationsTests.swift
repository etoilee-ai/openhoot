import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

struct SkydiveMemoryApplicationsTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    private func application(_ id: String, name: String, version: String) throws -> URL {
        let app = root.appending(path: UUID().uuidString + ".app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = [
            "CFBundlePackageType": "APPL", "CFBundleIdentifier": id, "CFBundleDisplayName": name,
            "CFBundleVersion": version, "CFBundleShortVersionString": "9.5",
        ]
        let bytes = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try bytes.write(to: contents.appending(path: "Info.plist"))
        return app
    }

    @Test func preservesExistingSaltedHashesAndSkipsDiscoveryWithoutRecords() throws {
        let old = #"{"routes":[],"salt":"00112233-4455-6677-8899-AABBCCDDEEFF","schema":1}"#
        let memory = try SkydiveMemory.decode(Data(old.utf8))
        #expect(memory.digest("com.example.test") == 0x9cf1_d4da_32f5_b5eb)
        let labels = SkydiveMemoryApplications.resolve(memory) {
            Issue.record("An empty archive must not enumerate apps.")
            return []
        }
        #expect(labels.isEmpty)
    }

    @Test func mapsRouteAndTimingRecordsOnlyWithoutAddingLabelsToArchive() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let routeApp = try application("com.example.route", name: "示例", version: "105")
        let timingApp = try application("com.example.timing", name: "Timer", version: "88")
        let other = try application("com.example.other", name: "Other", version: "45")
        var memory = SkydiveMemory()
        let route = SkydiveMemory.Surface(
            app: memory.digest("com.example.route"), build: memory.digest("104"), focus: .button, nearby: [])
        let timing = SkydiveMemory.Surface(
            app: memory.digest("com.example.timing"), build: memory.digest("88"), focus: .button, nearby: [])
        memory.routes = [
            .init(
                surface: route, steps: [.init(tool: .click, target: .button, evidence: .appeared, effect: .menu)],
                support: 1, day: 1)
        ]
        memory.timings = [
            .init(
                transition: .init(surface: timing, tool: .click, target: .button, next: .dialog),
                ticks: 8, repeated: true, day: 1)
        ]
        let original = try memory.encoded()
        let labels = SkydiveMemoryApplications.resolve(memory) { [routeApp, timingApp, other] }
        #expect(labels.count == 2)
        #expect(labels[route.app]?.name == "示例")
        #expect(labels[route.app]?.version == "105")
        #expect(labels[route.app]?.build == memory.digest("105"))
        #expect(labels[timing.app]?.build == timing.build)
        #expect(try memory.encoded() == original)

        let duplicate = try application("com.example.route", name: "Duplicate", version: "201")
        let link = root.appending(path: "Link.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: duplicate)
        let filtered = SkydiveMemoryApplications.resolve(memory) { [routeApp, link] }
        #expect(filtered[route.app]?.version == "105")
        #expect(filtered[timing.app] == nil)
        let conflict = SkydiveMemoryApplications.resolve(memory) { [routeApp, duplicate, routeApp] }
        #expect(conflict.isEmpty)
    }
}
