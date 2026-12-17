import Foundation

/// Geometry from one foreground AX snapshot. Layout alone does not imply interactivity.
struct SkydiveLayout: Sendable {
    private struct Box: Hashable, Sendable {
        let x, y, width, height: Int
        let midX, midY: Int
        var area: Int { width * height }

        init?(_ rect: CGRect) {
            guard let x = Int32(exactly: rect.minX.rounded()), let y = Int32(exactly: rect.minY.rounded()),
                let width = Int32(exactly: rect.width.rounded()), let height = Int32(exactly: rect.height.rounded()),
                let midX = Int32(exactly: rect.midX.rounded()), let midY = Int32(exactly: rect.midY.rounded()),
                width > 1, height > 1
            else { return nil }
            self.x = Int(x)
            self.y = Int(y)
            self.width = Int(width)
            self.height = Int(height)
            self.midX = Int(midX)
            self.midY = Int(midY)
        }
    }

    private struct Cell: Hashable, Sendable {
        let role: String
        let width, height: Int
    }

    // Never copy arbitrary AX role strings, titles, values or references into the summary.
    private static let roles: Set<String> = [
        "article", "button", "cell", "checkbox", "column", "combobox", "dialog", "document", "form",
        "grid", "group", "handle", "image", "layoutitem", "link", "list", "listbox", "main", "menu",
        "menubutton", "menuitem", "navigation", "option", "outline", "page", "popover", "radiobutton",
        "region", "row", "scrollarea", "sheet", "slider", "splitter", "switch", "tab", "table",
        "tabpanel", "textfield", "toolbar", "treeitem", "webarea",
    ]

    private let window: SkydiveLiveFrames.Window
    private var surfaces = [Box: String]()
    private var cells = [Box: String]()

    init(window: SkydiveLiveFrames.Window) { self.window = window }

    mutating func observe(_ node: SkydiveObservation.Node) {
        guard node.visible, !node.hasAny(["disabled", "invalid", "busy"]),
            node.boundsSpace == nil || node.boundsSpace == "screen",
            node.sourceWindowId == nil || node.sourceWindowId == "w-\(window.id)",
            let bounds = node.bounds, let x = bounds["x"], let y = bounds["y"],
            let w = bounds["width"], let h = bounds["height"], w > 0, h > 0,
            x.isFinite, y.isFinite, (x + w).isFinite, (y + h).isFinite
        else { return }
        let token = node.role.lowercased()
        guard token != "application", token != "window" else { return }
        let role = Self.roles.contains(token) ? token : "unknown"
        let rect = CGRect(x: x, y: y, width: w, height: h)
        let visible = rect.intersection(window.bounds)
        guard !visible.isEmpty, let box = Box(visible) else { return }
        // Nested wrappers frequently duplicate a child's exact frame. Prefer the
        // more specific native role, independent of AX traversal order.
        if visible.width * visible.height >= window.bounds.width * window.bounds.height / 40 {
            surfaces[box] = Self.preferred(role, surfaces[box])
        }
        if visible == rect, node.name?.isEmpty != false {
            cells[box] = Self.preferred(role, cells[box])
        }
    }

    private static func preferred(_ role: String, _ other: String?) -> String {
        guard let other else { return role }
        return (generic(role), role) < (generic(other), other) ? role : other
    }

    private static func generic(_ role: String) -> Int {
        switch role {
        case "unknown": 2
        case "group", "layoutitem": 1
        default: 0
        }
    }

    /// Only unnamed, repeated elements. A center is an observation location, not a
    /// claim that the element can be clicked or that any particular tool is active.
    struct Samples: Sendable {
        let window: SkydiveLiveFrames.Window
        let centers: [CGPoint]
        let expires: ContinuousClock.Instant

        func points(in current: SkydiveLiveFrames.Window, at now: ContinuousClock.Instant) -> [CGPoint] {
            guard current == window, now < expires else { return [] }
            return centers
        }
    }

    var samples: Samples? {
        let groups = Dictionary(grouping: cells) { box, role in
            Cell(role: role, width: box.width, height: box.height)
        }
        let repeated = groups.values.filter { $0.count > 1 }.flatMap { $0.map(\.key) }
        guard !repeated.isEmpty else { return nil }
        let centers = repeated.sorted { ($0.midY, $0.midX) < ($1.midY, $1.midX) }
            .prefix(128).map { CGPoint(x: $0.midX, y: $0.midY) }
        return Samples(window: window, centers: centers, expires: .now + .seconds(12))
    }

    var summary: String {
        var rows = [Cell: [Int: [Int]]]()
        for (box, role) in cells {
            let cell = Cell(role: role, width: box.width, height: box.height)
            rows[cell, default: [:]][box.midY, default: []].append(box.midX)
        }
        var grids = [(count: Int, line: String)]()
        for (cell, byRow) in rows {
            // Combine rows only when every column exists on each row. Never fill gaps.
            var aligned = [[Int]: [Int]]()
            for (y, xs) in byRow { aligned[xs.sorted(), default: []].append(y) }
            for (xs, ys) in aligned where xs.count * ys.count > 1 {
                let line =
                    "\(cell.role) \(cell.width)x\(cell.height) centers x=[\(Self.axis(xs))] y=[\(Self.axis(ys.sorted()))]"
                grids.append((xs.count * ys.count, line))
            }
        }
        grids.sort { $0.count == $1.count ? $0.line < $1.line : $0.count > $1.count }
        let boxes = surfaces.sorted {
            (Self.generic($0.value), -$0.key.area, $0.key.y, $0.key.x, $0.key.width)
                < (Self.generic($1.value), -$1.key.area, $1.key.y, $1.key.x, $1.key.width)
        }.map { box, role in "\(role) \(box.x),\(box.y),\(box.width),\(box.height)" }
        guard !boxes.isEmpty || !grids.isEmpty else { return "" }
        var result = "Screen layout (x,y,w,h)"
        let lines = Array(boxes.prefix(4)) + grids.map(\.line) + boxes.dropFirst(4)
        for line in lines where result.count + 1 + line.count <= 550 {
            result += "\n" + line
        }
        return result
    }

    private static func axis(_ positions: [Int]) -> String {
        if positions.count > 6 {
            let step = positions[1] - positions[0]
            if positions.enumerated().allSatisfy({ positions[0] + $0.offset * step == $0.element }) {
                return "\(positions[0])...\(positions[positions.count - 1]) step \(step)"
            }
        }
        return positions.prefix(12).map(String.init).joined(separator: ",") + (positions.count > 12 ? ",…" : "")
    }
}
