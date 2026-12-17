import Foundation

let allowed: [String: Set<String>] = [
    // OpenHootContracts carries plain wire values, including the connector binding schema; every core layer may report a CoreProblem.
    "OpenHootSupport": ["OpenHootContracts", "OpenHootConnectorContracts"], "CSQLite": [],
    "OpenHootContracts": ["OpenHootConnectorContracts"], "OpenHootInterface": [],
    // Local runtime log, heartbeats and resource samples; shared by App and core, depends on nothing.
    "OpenHootTelemetry": [],
    "OpenHootDomain": ["OpenHootSupport", "OpenHootContracts", "OpenHootConnectorContracts"],
    "OpenHootPorts": ["OpenHootConnectorContracts", "OpenHootDomain", "OpenHootTelemetry", "OpenHootContracts"],
    "OpenHootConnectorContracts": [],
    "OpenHootMCP": ["OpenHootConnectorContracts", "NIOCore", "NIOHTTP1", "NIOPosix"],
    "OpenHootComputerUse": ["OpenHootConnectorContracts", "OpenHootMCP"],
    "OpenHootConnectors": ["OpenHootConnectorContracts", "OpenHootMCP", "OpenHootComputerUse"],
    "OpenHootConnectorExecution": ["OpenHootConnectors", "OpenHootConnectorContracts", "OpenHootMCP"],
    "OpenHootConfiguration": ["OpenHootSupport", "OpenHootContracts"],
    "OpenHootPersistence": [
        "OpenHootConnectorContracts",
        "CSQLite", "OpenHootPorts", "OpenHootSupport", "OpenHootConfiguration", "OpenHootDomain",
        "OpenHootContracts",
    ],
    "CTranscribe": [], "OpenHootModelLibrary": [],
    "OpenHootKit": ["OpenHootModelLibrary", "CTranscribe", "NIOCore", "NIOHTTP1", "NIOPosix"],
    "OpenHootLocalSpeech": [
        "OpenHootKit", "OpenHootModelLibrary", "OpenHootContracts", "OpenHootDomain", "OpenHootPorts",
        "OpenHootSupport",
    ],
    "OpenHootIntelligence": [
        "OpenHootPorts", "OpenHootSupport", "OpenHootDomain",
        "OpenHootConfiguration",
        "OpenHootContracts", "OpenHootTelemetry",
    ],
    "OpenHootExecution": [
        "OpenHootPorts", "OpenHootSupport", "OpenHootDomain", "OpenHootConfiguration", "OpenHootTelemetry",
        "OpenHootContracts",
        "OpenHootConnectorContracts", "OpenHootConnectorExecution",
    ],
    "OpenHootApplication": [
        "OpenHootSupport", "OpenHootDomain", "OpenHootContracts", "OpenHootConfiguration", "OpenHootPorts",
        "OpenHootTelemetry",
    ],
    "OpenHootTransport": [
        "OpenHootConfiguration", "OpenHootApplication", "OpenHootContracts", "OpenHootSupport", "NIOCore",
        "NIOPosix", "NIOHTTP1", "NIOWebSocket",
    ],
    "OpenHootComposition": [
        "OpenHootPersistence", "OpenHootApplication", "OpenHootConfiguration", "OpenHootDomain",
        "OpenHootPorts",
        "OpenHootLocalSpeech", "OpenHootIntelligence", "OpenHootExecution", "OpenHootContracts",
        "OpenHootTelemetry", "OpenHootSupport",
        "OpenHootConnectorExecution",
    ],
    "OpenHootCoreService": [
        "OpenHootConnectorExecution", "OpenHootExecution",
        "OpenHootComposition", "OpenHootApplication", "OpenHootTransport", "OpenHootConfiguration",
        "OpenHootConnectorContracts",
        "OpenHootSupport",

        "OpenHootContracts",
    ],
    "OpenHootClient": ["OpenHootConnectorContracts", "OpenHootContracts", "OpenHootPageRendering"],
    // The narrow Objective-C exception boundary is private to the microphone adapter.
    "OpenHootAudioTap": [],
    "OpenHootDesktop": [
        "CSQLite",
        "OpenHootModelLibrary",
        "OpenHootInterface", "OpenHootContracts", "OpenHootConfiguration", "OpenHootTelemetry", "OpenHootAudioTap",
        "OpenHootConnectors",
        "OpenHootConnectorContracts", "Sparkle",
    ],
    "OpenHootPresentation": ["OpenHootInterface", "OpenHootContracts"],
    "OpenHootPageRendering": ["OpenHootContracts"],
    // The waveform's spectrum and capsule springs come from apple-like-waves.
    "OpenHootViews": [
        "OpenHootModelLibrary",
        "OpenHootPresentation", "OpenHootInterface", "OpenHootDesktop", "OpenHootContracts", "OpenHootClient",
        "OpenHootPageRendering",
        "OpenHootConnectorContracts", "SpectrumCore", "SpectrumUI",
    ],
    "OpenHootApp": [
        "OpenHootConfiguration",
        "OpenHootViews", "OpenHootPresentation", "OpenHootInterface", "OpenHootDesktop", "OpenHootClient",
        "OpenHootContracts", "OpenHootTelemetry",
        "OpenHootConnectors",
    ],
]
let manifest =
    try JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile())
    as! [String: Any]
let targets = manifest["targets"] as! [[String: Any]]
var failures: [String] = []
let imports = try NSRegularExpression(pattern: #"(?m)^\s*(?:@testable\s+)?import\s+(\w+)"#)
for target in targets {
    let name = target["name"] as! String
    guard let permitted = allowed[name] else {
        if target["type"] as? String != "test",
            !(target["path"] as? String ?? "").hasPrefix("tests/")
        {
            failures.append("Unclassified production target: \(name)")
        }
        continue
    }
    let desktopTargets: Set<String> = [
        "OpenHootApp", "OpenHootViews", "OpenHootPresentation", "OpenHootInterface",
        "OpenHootDesktop", "OpenHootClient", "OpenHootPageRendering", "OpenHootAudioTap",
    ]
    let owner: String
    if name.hasPrefix("OpenHootConnector") || name == "OpenHootMCP" || name == "OpenHootComputerUse" {
        owner = "connectors"
    } else if desktopTargets.contains(name) {
        owner = "desktop"
    } else {
        owner = "core"
    }
    let expectedPath = "packages/\(owner)/src/\(name)"
    if target["path"] as? String != expectedPath {
        failures.append("Source ownership: \(name) must live at \(expectedPath)")
    }
    let dependencies = Set(
        (target["dependencies"] as! [[String: Any]]).compactMap { item in
            (item["byName"] as? [Any])?.first as? String
                ?? (item["target"] as? [Any])?.first as? String
                ?? (item["product"] as? [Any])?.first as? String
        })
    for dependency in dependencies.subtracting(permitted) {
        failures.append("Forbidden dependency: \(name) -> \(dependency)")
    }
    let directory = URL(fileURLWithPath: target["path"] as? String ?? expectedPath)
    let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)!
    for case let file as URL in files where file.pathExtension == "swift" {
        let source = try String(contentsOf: file, encoding: .utf8)
        let ns = source as NSString
        for match in imports.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            let imported = ns.substring(with: match.range(at: 1))
            // Crash diagnostics are parsed in OpenHootTelemetry; only the macOS adapter subscribes.
            if owner == "connectors", ["AppKit", "UIKit", "SwiftUI"].contains(imported) {
                failures.append("Connector UI belongs in a platform package: \(name)/\(file.lastPathComponent)")
            }
            if imported == "MetricKit", name != "OpenHootDesktop" {
                failures.append(
                    "MetricKit belongs in OpenHootDesktop: \(name)/\(file.lastPathComponent)")
            }
            if allowed[imported] != nil || imported.hasPrefix("NIO") || imported == "Sparkle" {
                if !dependencies.contains(imported) {
                    failures.append(
                        "Undeclared import: \(name) -> \(imported) (\(file.lastPathComponent))")
                }
            }
        }
        if ["OpenHootConnectorContracts", "OpenHootDomain", "OpenHootPresentation", "OpenHootViews"].contains(name) {
            for operation in ["URLSession", "FileManager", "Process(", "NSPasteboard"]
            where source.contains(operation) {
                failures.append(
                    "I/O belongs in an adapter: \(name)/\(file.lastPathComponent): \(operation)")
            }
        }
        if ["OpenHootIntelligence", "OpenHootLocalSpeech", "OpenHootModelLibrary", "OpenHootKit"].contains(name) {
            for forbidden in ["https://", "wss://", "URLSession", "URLRequest", "keyEnv", "PageCredentials"]
            where source.contains(forbidden) {
                failures.append(
                    "Local model adapters must not contact hosted inference services: \(file.lastPathComponent): \(forbidden)"
                )
            }
        }
        if name == "OpenHootViews", source.contains("ProcessInfo.processInfo.environment") {
            failures.append(
                "Pass normalized launch settings from App composition: \(name)/\(file.lastPathComponent)"
            )
        }
    }
}
if !failures.isEmpty {
    for failure in failures { FileHandle.standardError.write(Data((failure + "\n").utf8)) }
    exit(1)
}
print("Module dependency and I/O boundaries passed")
