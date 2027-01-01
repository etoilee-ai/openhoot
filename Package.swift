// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenHoot",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "OpenHoot", targets: ["OpenHootApp"]),
        .executable(name: "OpenHootCore", targets: ["OpenHootCoreService"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.100.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
        .package(url: "https://github.com/kmgcc/apple-like-waves.git", exact: "1.3.0"),
    ],
    targets: [
        .target(name: "OpenHootTestSupport", path: "tests/OpenHootTestSupport"),
        .executableTarget(
            name: "OpenHootTransportSmoke", dependencies: ["OpenHootTestSupport"],
            path: "tests/OpenHootTransportSmoke"
        ),
        .executableTarget(
            name: "OpenHootPackageSmoke",
            dependencies: ["OpenHootTestSupport", "OpenHootDesktop", "OpenHootInterface"],
            path: "tests/OpenHootPackageSmoke"),
        // Opt-in physical microphone check; never run by offline CI or ship in OpenHoot.app.
        .executableTarget(
            name: "OpenHootMicrophoneSmoke",
            dependencies: ["OpenHootDesktop", "OpenHootInterface", "OpenHootPresentation", "OpenHootViews"],
            path: "tests/OpenHootMicrophoneSmoke"),
        .target(name: "OpenHootSupport", dependencies: ["OpenHootContracts", "OpenHootConnectorContracts"]),
        .target(name: "OpenHootTelemetry"),
        .systemLibrary(name: "CTranscribe", pkgConfig: "openhoot-transcribe"),
        .target(
            name: "OpenHootModelLibrary",
            resources: [.embedInCode("models.json"), .embedInCode("polish.json"), .embedInCode("variants.json")]),
        .target(
            name: "OpenHootKit",
            dependencies: [
                "CTranscribe", "OpenHootModelLibrary",
                .product(name: "NIOCore", package: "swift-nio"), .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ],
            resources: [.copy("Resources/silero-vad-v6.2-F32.gguf"), .copy("Resources/Silero-LICENSE.txt")],
            linkerSettings: [
                .linkedLibrary("c++"), .linkedFramework("Accelerate"),
                .linkedFramework("Metal"), .linkedFramework("MetalKit"),
            ]),
        .systemLibrary(name: "CSQLite"),
        .target(
            name: "OpenHootPorts",
            dependencies: ["OpenHootConnectorContracts", "OpenHootDomain", "OpenHootTelemetry", "OpenHootContracts"]),
        .target(name: "OpenHootConnectorContracts"),
        .target(
            name: "OpenHootMCP",
            dependencies: [
                "OpenHootConnectorContracts", .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"), .product(name: "NIOPosix", package: "swift-nio"),
            ]),
        .target(
            name: "OpenHootComputerUse", dependencies: ["OpenHootConnectorContracts", "OpenHootMCP"],
            path: "packages/connectors/src/OpenHootComputerUse", resources: [.embedInCode("manifest.json")]),
        .target(
            name: "OpenHootConnectors",
            dependencies: ["OpenHootConnectorContracts", "OpenHootMCP", "OpenHootComputerUse"]),
        .target(
            name: "OpenHootConnectorExecution",
            dependencies: ["OpenHootConnectorContracts", "OpenHootConnectors", "OpenHootMCP"]),
        .target(
            name: "OpenHootComposition",
            dependencies: [
                "OpenHootPersistence", "OpenHootApplication", "OpenHootConfiguration", "OpenHootDomain",
                "OpenHootPorts", "OpenHootLocalSpeech", "OpenHootIntelligence", "OpenHootExecution",
                "OpenHootContracts",
                "OpenHootTelemetry", "OpenHootSupport",
                "OpenHootConnectorExecution",
            ]),
        .target(name: "OpenHootContracts", dependencies: ["OpenHootConnectorContracts"]),
        .target(
            name: "OpenHootDomain",
            dependencies: ["OpenHootSupport", "OpenHootContracts", "OpenHootConnectorContracts"]),
        .target(
            name: "OpenHootConfiguration", dependencies: ["OpenHootSupport", "OpenHootContracts"],
            exclude: ["Resources/AppIcons/svg"],
            resources: [
                .copy("Resources/policy.json"), .copy("Resources/debug.html"),
                .copy("Resources/Brand/icon.svg"), .copy("Resources/Brand/mark.svg"),
            ]
                + ["echo", "halo", "fold", "arc"].flatMap { icon in
                    ["light", "dark", "mark"].map { .copy("Resources/AppIcons/\(icon)-\($0).png") }
                }),
        .target(
            name: "OpenHootPersistence",
            dependencies: [
                "OpenHootConnectorContracts",
                "CSQLite", "OpenHootPorts", "OpenHootSupport", "OpenHootConfiguration", "OpenHootDomain",
                "OpenHootContracts",
            ]),
        .target(
            name: "OpenHootLocalSpeech",
            dependencies: [
                "OpenHootKit", "OpenHootModelLibrary", "OpenHootContracts", "OpenHootDomain", "OpenHootPorts",
                "OpenHootSupport",
            ]),
        .target(
            name: "OpenHootIntelligence",
            dependencies: [
                "OpenHootPorts", "OpenHootSupport", "OpenHootDomain",
                "OpenHootConfiguration", "OpenHootContracts", "OpenHootTelemetry",
            ]),
        .target(
            name: "OpenHootExecution",
            dependencies: [
                "OpenHootPorts", "OpenHootSupport", "OpenHootDomain", "OpenHootConfiguration", "OpenHootTelemetry",
                "OpenHootContracts",
                "OpenHootConnectorContracts", "OpenHootConnectorExecution",
            ]),
        .target(
            name: "OpenHootApplication",
            dependencies: [
                "OpenHootSupport", "OpenHootDomain", "OpenHootContracts", "OpenHootConfiguration",
                "OpenHootPorts", "OpenHootTelemetry",
            ]),
        .target(
            name: "OpenHootTransport",
            dependencies: [
                "OpenHootConfiguration", "OpenHootApplication", "OpenHootContracts", "OpenHootSupport",
            ]
                + ["NIOCore", "NIOPosix", "NIOHTTP1", "NIOWebSocket"].map {
                    .product(name: $0, package: "swift-nio")
                }),
        .executableTarget(
            name: "OpenHootCoreService",
            dependencies: [
                "OpenHootConnectorExecution", "OpenHootExecution",
                "OpenHootComposition", "OpenHootApplication", "OpenHootTransport", "OpenHootConfiguration",
                "OpenHootSupport",
                "OpenHootConnectorContracts",
                "OpenHootContracts",
            ]),
        .target(name: "OpenHootInterface"),
        .target(
            name: "OpenHootClient",
            dependencies: ["OpenHootConnectorContracts", "OpenHootContracts", "OpenHootPageRendering"]),
        // AVFAudio's legacy tap API raises NSException, which Swift cannot catch.
        .target(
            name: "OpenHootAudioTap",
            cSettings: [.unsafeFlags(["-fobjc-arc", "-fobjc-arc-exceptions"])]),
        .target(
            name: "OpenHootDesktop",
            dependencies: [
                "OpenHootModelLibrary", "OpenHootSupport",
                "OpenHootInterface", "OpenHootContracts", "OpenHootConfiguration", "OpenHootTelemetry",
                "OpenHootAudioTap",
                "OpenHootConnectors",
                "OpenHootConnectorContracts", .product(name: "Sparkle", package: "Sparkle"),
            ]),
        .target(name: "OpenHootPresentation", dependencies: ["OpenHootInterface", "OpenHootContracts"]),
        .target(
            name: "OpenHootPageRendering", dependencies: ["OpenHootContracts"],
            resources: [.process("Resources")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(
            name: "OpenHootViews",
            dependencies: [
                "OpenHootModelLibrary",
                "OpenHootPresentation", "OpenHootInterface", "OpenHootDesktop", "OpenHootContracts",
                "OpenHootClient",
                "OpenHootPageRendering",
                "OpenHootConnectorContracts",
                .product(name: "SpectrumCore", package: "apple-like-waves"),
                .product(name: "SpectrumUI", package: "apple-like-waves"),
            ]),
        .executableTarget(
            name: "OpenHootApp",
            dependencies: [
                "OpenHootConfiguration",
                "OpenHootViews", "OpenHootPresentation", "OpenHootInterface", "OpenHootDesktop",
                "OpenHootClient",
                "OpenHootContracts", "OpenHootTelemetry",
                "OpenHootConnectors",
            ],
            linkerSettings: [
                // Ad hoc builds can launch even when hardened runtime refuses the unsigned-team framework.
                .unsafeFlags([
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                    "-Xlinker", "-weak_framework", "-Xlinker", "Sparkle",
                ])
            ]),
        .testTarget(
            name: "OpenHootCoreTests",
            dependencies: [
                "OpenHootModelLibrary", "OpenHootKit", "OpenHootLocalSpeech",
                "CSQLite",
                "OpenHootComposition",
                "OpenHootContracts", "OpenHootPorts", "OpenHootSupport", "OpenHootDomain",
                "OpenHootConfiguration",
                "OpenHootPersistence", "OpenHootIntelligence", "OpenHootExecution",
                "OpenHootApplication", "OpenHootTransport", "OpenHootTelemetry",
                "OpenHootConnectorContracts", "OpenHootConnectorExecution", "OpenHootMCP",
            ], path: "tests/OpenHootCoreTests"),
        .testTarget(
            name: "OpenHootAppTests",
            dependencies: [
                "OpenHootModelLibrary",
                "OpenHootViews", "OpenHootPresentation", "OpenHootInterface", "OpenHootDesktop", "OpenHootTestSupport",
                "OpenHootClient",
                "OpenHootContracts", "OpenHootPageRendering", "OpenHootTelemetry", "OpenHootConnectors",
                "OpenHootConnectorContracts", "OpenHootMCP", "OpenHootConnectorExecution", "CSQLite",
                .product(name: "Sparkle", package: "Sparkle"),
            ], path: "tests/OpenHootAppTests"),
        .testTarget(
            name: "OpenHootPageTests",
            dependencies: [
                "OpenHootConfiguration", "OpenHootContracts",
                "OpenHootPageRendering",
            ], path: "tests/OpenHootPageTests", swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)

// One native dependency graph, with source ownership matching the pnpm workspace.
let desktopTargets: Set<String> = [
    "OpenHootApp", "OpenHootViews", "OpenHootPresentation", "OpenHootInterface",
    "OpenHootDesktop", "OpenHootClient", "OpenHootPageRendering", "OpenHootAudioTap",
]
let connectorTargets: Set<String> = [
    "OpenHootConnectorContracts", "OpenHootMCP", "OpenHootConnectors", "OpenHootConnectorExecution",
]
for target in package.targets where target.path == nil {
    let owner: String
    switch target.name {
    case let name where connectorTargets.contains(name): owner = "connectors"
    case let name where desktopTargets.contains(name): owner = "desktop"
    default: owner = "core"
    }
    target.path = "packages/\(owner)/src/\(target.name)"
}
