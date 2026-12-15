import Foundation

// Selects the Swift suites a change can affect. Reads `swift package dump-package` from standard
// input, takes the changed repository paths as arguments and prints `all`, `none` or a
// `swift test --filter` expression over `<test target>.<suite>/` identifiers; the reasons go to
// standard error. A suite is affected when its file
// - changed, or references a type declared by a changed test file of its target;
// - imports a changed module or any module that depends on one (launching the helper counts as
//   importing it);
// - names a changed repository file in a string literal (scanned sources, shared fixtures);
// - uses a type declared by a selected helper, a file without tests, of its target.
// A changed or deleted helper, a deleted test file, a test resource, and a selected helper that
// declares no type affect their whole target. A manifest change, or a change to the local-only
// test list or its helper (which decide what CI runs), affects everything.

func note(_ line: String) { FileHandle.standardError.write(Data((line + "\n").utf8)) }

func finish(_ result: String, _ reason: String) -> Never {
    note(reason)
    print(result)
    exit(0)
}

func matches(_ pattern: String, _ source: String, group: Int = 1) -> [String] {
    let expression = try! NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
    let ns = source as NSString
    return expression.matches(in: source, range: NSRange(location: 0, length: ns.length)).map {
        ns.substring(with: $0.range(at: group))
    }
}

struct Target {
    let name: String
    let type: String
    let path: String
    let dependencies: [String]
}

struct TestFile {
    let path: String
    let target: String
    let source: String
    let imports: Set<String>
    // Top-level types and extensions: suite names, plus helpers that match no test identifier.
    let declared: [String]
    // Top-level types other files may use.
    let types: [String]
    let hasTests: Bool
    let literals: [String]
}

let manifest =
    try JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile())
    as! [String: Any]
let changed = Array(CommandLine.arguments.dropFirst())

let everything = [
    "Package.swift", "Package.resolved", "tests/local-only-tests.txt",
    "scripts/checks/local-only-tests.sh",
]
if let file = changed.first(where: everything.contains) {
    finish("all", "\(file) changed: every suite is affected")
}

let targets: [Target] = (manifest["targets"] as! [[String: Any]]).compactMap { target in
    guard let path = target["path"] as? String else { return nil }
    let dependencies = (target["dependencies"] as? [[String: Any]] ?? []).compactMap {
        dependency -> String? in
        for kind in ["byName", "target", "product"] {
            if let value = dependency[kind] as? [Any], let name = value.first as? String {
                return name
            }
        }
        return nil
    }
    return Target(
        name: target["name"] as! String, type: target["type"] as! String, path: path,
        dependencies: dependencies)
}
let testTargets = targets.filter { $0.type == "test" }.sorted { $0.name < $1.name }
let moduleTargets = targets.filter { $0.type != "test" }

func owner(_ file: String, among list: [Target]) -> Target? {
    list.filter { file.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count }
}

let declaration =
    #"^(?:@\w+(?:\([^)\n]*\))?\s+)*"#
    + #"(?:(?:final|public|private|fileprivate|internal|open|nonisolated)\s+)*"#
    + #"(class|struct|actor|enum|extension)\s+(\w+)"#
var testFiles: [TestFile] = []
for target in testTargets {
    let root = URL(fileURLWithPath: target.path).resolvingSymlinksInPath()
    let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
    for case let found as URL in files where found.pathExtension == "swift" {
        let url = found.resolvingSymlinksInPath()
        let source = try String(contentsOf: url, encoding: .utf8)
        let kinds = matches(declaration, source, group: 1)
        let names = matches(declaration, source, group: 2)
        var imports = Set(matches(#"^\s*(?:@\w+\s+)*import\s+(\w+)"#, source))
        // A suite that launches the built helper exercises every module the helper links.
        if source.contains("OPENHOOT_TEST_HELPER") || source.contains("coreHelperURL(") {
            imports.insert("OpenHootCoreService")
        }
        testFiles.append(
            TestFile(
                path: target.path + "/" + url.path.dropFirst(root.path.count + 1),
                target: target.name, source: source,
                imports: imports,
                declared: names,
                types: zip(kinds, names).filter { $0.0 != "extension" }.map { $0.1 },
                hasTests: !matches(#"(func\s+test\w*\s*\(|@Test\b)"#, source, group: 0).isEmpty,
                // A dynamic fixture name still depends on its literal directory prefix.
                literals: matches(#""([^"\\\n]+)""#, source) + matches(#""([^"\\\n]+/)\\\("#, source)))
    }
}

var wholeTargets = Set<String>()
var selected = Set<String>()
var changedModules = Set<String>()
var reasons: [String] = []

// Files of the same target that name one of the file's types.
func users(of test: TestFile) -> [TestFile] {
    testFiles.filter { other in
        other.target == test.target && other.path != test.path
            && test.types.contains { type in
                !matches(#"\b\#(type)\b"#, other.source, group: 0).isEmpty
            }
    }
}

func references(_ literal: String, _ path: String) -> Bool {
    path == literal || path.hasPrefix(literal.hasSuffix("/") ? literal : literal + "/")
}

for file in changed {
    if let target = owner(file, among: testTargets) {
        guard file.hasSuffix(".swift") else {
            wholeTargets.insert(target.name)
            reasons.append("\(file): resource of \(target.name)")
            continue
        }
        // A deleted test file has no suites left. Running its target compiles every remaining use.
        guard let test = testFiles.first(where: { $0.path == file }) else {
            wholeTargets.insert(target.name)
            reasons.append("\(file): deleted from \(target.name)")
            continue
        }
        guard test.hasTests else {
            wholeTargets.insert(target.name)
            reasons.append("\(file): shared helper of \(target.name)")
            continue
        }
        selected.insert(test.path)
        let callers = users(of: test)
        selected.formUnion(callers.map(\.path))
        reasons.append("\(file): changed suite, used by \(callers.count) other file(s)")
        continue
    }
    if let module = owner(file, among: moduleTargets) {
        changedModules.insert(module.name)
    }
    // Tests read repository files by a path from the root, and shared fixtures by a path or name
    // under tests/.
    let fixture = file.hasPrefix("tests/") ? String(file.dropFirst("tests/".count)) : nil
    let readers = testFiles.filter { test in
        test.literals.contains { literal in
            if literal.contains("/"), references(literal, file) { return true }
            guard let fixture else { return false }
            return references(literal, fixture)
                || literal == (fixture as NSString).lastPathComponent
        }
    }
    if !readers.isEmpty {
        selected.formUnion(readers.map(\.path))
        let names = readers.map { ($0.path as NSString).lastPathComponent }
        reasons.append("\(file): read by \(names.joined(separator: ", "))")
    }
}

var dependents: [String: Set<String>] = [:]
for target in targets {
    for dependency in target.dependencies {
        dependents[dependency, default: []].insert(target.name)
    }
}
var affected = changedModules
var pending = Array(changedModules)
while let module = pending.popLast() {
    for dependent in dependents[module] ?? [] where affected.insert(dependent).inserted {
        pending.append(dependent)
    }
}
if !changedModules.isEmpty {
    let importers = testFiles.filter { !$0.imports.isDisjoint(with: affected) }
    selected.formUnion(importers.map(\.path))
    let modules = changedModules.sorted().joined(separator: ", ")
    reasons.append(
        "Changed modules \(modules) reach \(affected.count) module(s), "
            + "imported by \(importers.count) test file(s)")
}

// A selected helper reaches the suites that use its types, through other helpers too; one that
// declares no type is reached through free functions or extensions, so its whole target runs.
var helpers = testFiles.filter { selected.contains($0.path) && !$0.hasTests }
while let helper = helpers.popLast() {
    guard !helper.types.isEmpty else {
        if wholeTargets.insert(helper.target).inserted {
            reasons.append(
                "\(helper.path): selected helper without types, \(helper.target) runs whole")
        }
        continue
    }
    let reached = users(of: helper).filter { selected.insert($0.path).inserted }
    helpers.append(contentsOf: reached.filter { !$0.hasTests })
    if !reached.isEmpty {
        reasons.append("\(helper.path): selected helper, used by \(reached.count) more file(s)")
    }
}

for reason in reasons { note(reason) }
var alternatives: [String] = []
var total = 0
for target in testTargets {
    let files = testFiles.filter { $0.target == target.name }
    let chosen = files.filter { selected.contains($0.path) }
    if wholeTargets.contains(target.name) || (!files.isEmpty && chosen.count == files.count) {
        alternatives.append(target.name + #"\."#)
        total += files.count
        note("\(target.name): every file")
    } else if !chosen.isEmpty {
        let suites = Set(chosen.flatMap(\.declared)).sorted()
        alternatives.append(target.name + #"\.("# + suites.joined(separator: "|") + ")/")
        total += chosen.count
        note("\(target.name): \(chosen.count) of \(files.count) files")
    }
}
if total == testFiles.count { finish("all", "Every suite is affected") }
if alternatives.isEmpty { finish("none", "No Swift suite is affected") }
print("^(" + alternatives.joined(separator: "|") + ")")
