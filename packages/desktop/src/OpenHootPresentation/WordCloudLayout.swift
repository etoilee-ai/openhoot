import CoreGraphics
import Foundation

package enum WordCloudLayout {
    package struct Item: Equatable, Sendable {
        package let id: String
        package let heat: Double
        package let size: CGSize

        package init(id: String, heat: Double, size: CGSize) {
            self.id = id
            self.heat = heat
            self.size = size
        }
    }

    package static let gap = CGSize(width: 11, height: 8)
    package static let settledDeadBand = 6.0
    package static let relocation = 92.0
    private static let goldenAngle = 2.399963229728653
    private static let minimumCell = 130.0

    package static func place(_ items: [Item], from previous: [String: CGPoint]) -> [String: CGPoint] {
        let warm = !previous.isEmpty
        let order = ranked(items)
        var bodies = order.enumerated().map { rank, item in
            let slot = spiral(rank)
            let start =
                previous[item.id].flatMap { rank > 0 && abs(ring($0) - slot.radius) <= relocation ? $0 : nil }
                ?? slot.point
            return Body(
                x: start.x, y: start.y, targetRadius: slot.radius, width: item.size.width,
                height: item.size.height)
        }
        relax(&bodies, deadBand: warm ? settledDeadBand : 0)
        return Dictionary(
            zip(order, bodies).map { ($0.id, CGPoint(x: $1.x, y: $1.y)) }, uniquingKeysWith: { first, _ in first })
    }

    package static func ranked(_ items: [Item]) -> [Item] {
        items.enumerated().sorted { lhs, rhs in
            lhs.element.heat != rhs.element.heat ? lhs.element.heat > rhs.element.heat : lhs.offset < rhs.offset
        }.map(\.element)
    }

    private struct Body {
        var x: Double
        var y: Double
        let targetRadius: Double
        let width: Double
        let height: Double
    }

    private static func spiral(_ rank: Int) -> (point: CGPoint, radius: Double) {
        let radius = rank == 0 ? 0 : 46 * Double(rank).squareRoot()
        let angle = Double(rank) * goldenAngle
        return (CGPoint(x: cos(angle) * radius * 1.18, y: sin(angle) * radius * 0.92), radius)
    }

    private static func ring(_ point: CGPoint) -> Double { hypot(point.x / 1.18, point.y / 0.92) }

    private static func relax(_ bodies: inout [Body], deadBand: Double) {
        let reach = bodies.map { max($0.width + gap.width, $0.height + gap.height) }.reduce(minimumCell, max)
        for iteration in 0..<58 {
            let moved = collide(&bodies, cell: reach)
            tether(&bodies, deadBand: deadBand)
            if !moved && iteration > 12 { break }
        }
        var settlePasses = 0
        while settlePasses < 80 && collide(&bodies, cell: reach) { settlePasses += 1 }
    }

    private static func cell(_ x: Double, _ y: Double, size: Double) -> (Int, Int) {
        (Int(floor(x / size)), Int(floor(y / size)))
    }

    private static func key(_ column: Int, _ row: Int) -> Int {
        column << 32 | Int(UInt32(truncatingIfNeeded: row))
    }

    private static func collide(_ bodies: inout [Body], cell size: Double) -> Bool {
        var grid: [Int: [Int]] = [:]
        for index in bodies.indices {
            let (column, row) = cell(bodies[index].x, bodies[index].y, size: size)
            grid[key(column, row), default: []].append(index)
        }
        var moved = false
        for i in bodies.indices {
            let (column, row) = cell(bodies[i].x, bodies[i].y, size: size)
            for dx in -1...1 {
                for dy in -1...1 {
                    guard let neighbours = grid[key(column + dx, row + dy)] else { continue }
                    for j in neighbours where j > i {
                        moved = separate(&bodies, i, j) || moved
                    }
                }
            }
        }
        return moved
    }

    private static func separate(_ bodies: inout [Body], _ i: Int, _ j: Int) -> Bool {
        let a = bodies[i]
        let b = bodies[j]
        let minimumX = (a.width + b.width) * 0.5 + gap.width
        let minimumY = (a.height + b.height) * 0.5 + gap.height
        let dx = b.x - a.x
        let dy = b.y - a.y
        guard abs(dx) < minimumX && abs(dy) < minimumY else { return false }
        let penetrationX = minimumX - abs(dx)
        let penetrationY = minimumY - abs(dy)
        if penetrationX < penetrationY {
            let push = (dx >= 0 ? 1.0 : -1.0) * penetrationX * 0.5
            if a.targetRadius > 0 { bodies[i].x -= push }
            if b.targetRadius > 0 { bodies[j].x += push }
        } else {
            let push = (dy >= 0 ? 1.0 : -1.0) * penetrationY * 0.5
            if a.targetRadius > 0 { bodies[i].y -= push }
            if b.targetRadius > 0 { bodies[j].y += push }
        }
        return true
    }

    private static func tether(_ bodies: inout [Body], deadBand: Double) {
        for index in bodies.indices where bodies[index].targetRadius > 0 {
            let measured = ring(CGPoint(x: bodies[index].x, y: bodies[index].y))
            let radius = measured == 0 ? 1 : measured
            let gap = bodies[index].targetRadius - radius
            let excess = gap > deadBand ? gap - deadBand : gap < -deadBand ? gap + deadBand : 0
            let delta = excess * 0.18
            bodies[index].x += bodies[index].x / radius * delta
            bodies[index].y += bodies[index].y / radius * delta
        }
    }
}
