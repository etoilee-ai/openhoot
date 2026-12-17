import Foundation

// A manual fixture only. Neither the app nor the helper depends on this bundle.
let root = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent()
let output = root.deletingLastPathComponent().deletingLastPathComponent().appending(path: "output/skydive-native-bench")
let name = "OpenHootReactionLab"
let app = output.appending(path: name + ".app")
let contents = app.appending(path: "Contents")
let executable = contents.appending(path: "MacOS").appending(path: name)
try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
let plist = try PropertyListSerialization.data(
    fromPropertyList: [
        "CFBundleName": name, "CFBundleIdentifier": "org.openhoot.ReactionLab",
        "CFBundlePackageType": "APPL", "CFBundleExecutable": name, "CFBundleVersion": "1",
    ], format: .xml, options: 0)
try plist.write(to: contents.appending(path: "Info.plist"))

func run(_ command: String, _ arguments: [String]) throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: command)
    child.arguments = arguments
    try child.run()
    child.waitUntilExit()
    if child.terminationStatus != 0 { exit(child.terminationStatus) }
}

try run(
    "/usr/bin/xcrun",
    [
        "swiftc", "-swift-version", "6", "-parse-as-library", "-O", root.appending(path: "Board.swift").path,
        "-o", executable.path,
    ])
try run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
print(executable.path)

// Reuse the current debug build. This never launches the fixture or runs SwiftPM.
if CommandLine.arguments.dropFirst().elementsEqual(["--driver"]) {
    struct Metadata: Decodable {
        struct Command: Decodable {
            let moduleName: String
            let otherArguments: [String]
        }
        let swiftCommands: [String: Command]
    }
    let debug = output.deletingLastPathComponent().appending(path: "swift/debug").resolvingSymlinksInPath()
    let data = try Data(contentsOf: debug.appending(path: "description.json"))
    let build = try JSONDecoder().decode(Metadata.self, from: data)
    guard let args = build.swiftCommands.values.first(where: { $0.moduleName == "OpenHootAppTests" })?.otherArguments
    else { fatalError("Build the debug tests before compiling the native driver.") }
    let driver = output.appending(path: "Driver")
    var flags = [
        "swiftc", "-parse-as-library", "-swift-version", "6", "-package-name", "openhoot",
        "-I", debug.appending(path: "Modules").path,
    ]
    for i in args.indices.dropLast() where ["-target", "-Xcc", "-F", "-I", "-sdk"].contains(args[i]) {
        if i > 0 && args[i - 1] == "-Xcc" { continue }
        flags += [args[i], args[i + 1]]
    }
    let link = debug.appending(path: "OpenHoot.product/Objects.LinkFileList")
    let objects = try String(contentsOf: link, encoding: .utf8).split(separator: "\n").filter {
        !$0.contains("/OpenHootApp.build/")
    }
    let list = output.appending(path: "Driver.LinkFileList")
    try objects.joined(separator: "\n").write(to: list, atomically: true, encoding: .utf8)
    flags += [
        root.appending(path: "NativeBench.swift").path, root.appending(path: "Driver.swift").path,
        "@" + list.path, "-Xlinker", "-rpath", "-Xlinker", debug.path, "-framework", "Sparkle", "-o", driver.path,
    ]
    try run("/usr/bin/xcrun", flags)
    print(driver.path)
}
