import OpenHootInterface
import SwiftUI

/// The two miniatures share the parent scene's clock and its 360 × 206 drawing space.
private enum FlightData {
    static let ink = Color(red: 0.11, green: 0.13, blue: 0.17)
    static let muted = Color(red: 0.32, green: 0.36, blue: 0.41)
    static let grid = Color(red: 0.82, green: 0.85, blue: 0.87)

    static func ease(_ progress: Double, _ start: Double, _ end: Double) -> CGFloat {
        let t = min(1, max(0, (progress - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }

    static func move(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }
}

extension GraphicsContext {
    fileprivate func flightLabel(
        _ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 12,
        weight: Font.Weight = .regular, color: Color = FlightData.ink, anchor: UnitPoint = .center
    ) {
        let label = Text(verbatim: text).font(.system(size: size, weight: weight).monospacedDigit())
            .foregroundColor(color)
        draw(label, at: CGPoint(x: x, y: y), anchor: anchor)
    }

    fileprivate func flightBox(_ rect: CGRect, _ color: Color, radius: CGFloat = 0) {
        fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
    }
}

struct OnboardingFlightCalendar: View {
    let progress: Double

    static func target(_ progress: Double) -> CGPoint {
        let review = CGPoint(x: 222, y: 78)
        if progress < 0.42 {
            return FlightData.move(CGPoint(x: 66, y: 114), review, FlightData.ease(progress, 0, 0.28))
        }
        return FlightData.move(review, CGPoint(x: 290, y: 155), FlightData.ease(progress, 0.42, 0.73))
    }

    var body: some View {
        Canvas(opaque: true) { context, size in
            context.flightBox(CGRect(origin: .zero, size: size), .white)
            context.flightLabel(L10n.text("2026 年 6 月", "June 2026"), 15, 18, size: 17, weight: .bold, anchor: .leading)
            let days = [L10n.text("15 周一", "15 Mon"), L10n.text("16 周二", "16 Tue"), L10n.text("17 周三", "17 Wed")]
            for (column, day) in days.enumerated() {
                let x = 42 + 106 * CGFloat(column)
                context.flightLabel(day, x + 53, 46, weight: .semibold)
                context.flightBox(CGRect(x: x, y: 35, width: 1, height: 171), FlightData.grid)
            }
            for row in 0..<4 {
                let y = 61 + 37 * CGFloat(row)
                context.flightBox(CGRect(x: 42, y: y, width: 318, height: 1), FlightData.grid)
                context.flightLabel("\(9 + row):00", 35, y, size: 10, color: FlightData.muted, anchor: .trailing)
            }

            func meeting(
                _ name: String, day: Int, top: CGFloat, height: CGFloat,
                tint: Color, ink: Color, reveal: CGFloat = 1
            ) {
                guard reveal > 0 else { return }
                let x = 46 + 106 * CGFloat(day)
                var card = context
                card.opacity = Double(reveal)
                let y = top + 5 * (1 - reveal)
                card.flightBox(CGRect(x: x, y: y, width: 99, height: height), tint, radius: 4)
                card.flightBox(CGRect(x: x, y: y, width: 3, height: height), ink.opacity(0.65), radius: 1.5)
                card.flightLabel(name, x + 8, y + 12, size: 11, weight: .semibold, color: ink, anchor: .leading)
            }
            let blue = Color(red: 0.73, green: 0.86, blue: 1)
            let navy = Color(red: 0.05, green: 0.29, blue: 0.58)
            meeting(L10n.text("飞机设计", "Plane design"), day: 0, top: 64, height: 54, tint: blue, ink: navy)
            meeting(
                L10n.text("关卡设计", "Level design"), day: 1, top: 101, height: 56,
                tint: Color(red: 0.67, green: 0.91, blue: 0.81), ink: Color(red: 0.04, green: 0.35, blue: 0.26))
            meeting(
                L10n.text("试飞", "Flight test"), day: 0, top: 139, height: 32,
                tint: Color(red: 0.88, green: 0.80, blue: 1), ink: Color(red: 0.35, green: 0.15, blue: 0.58))
            meeting(
                L10n.text("试玩评审", "Playtest"), day: 1, top: 64, height: 33,
                tint: Color(red: 1, green: 0.85, blue: 0.66), ink: Color(red: 0.55, green: 0.25, blue: 0.03),
                reveal: FlightData.ease(progress, 0.28, 0.38))
            meeting(
                L10n.text("版本发布", "Release"), day: 2, top: 139, height: 48, tint: blue, ink: navy,
                reveal: FlightData.ease(progress, 0.73, 0.84))
        }.frame(width: 360, height: 206)
    }
}

struct OnboardingFlightSheet: View {
    let progress: Double

    private static let green = Color(red: 0.04, green: 0.46, blue: 0.27)
    private static let button = CGPoint(x: 328, y: 16)
    private static let totals = [1460, 2270, 1830, 2960, 3960]

    /// Formula bar, selected cell and pointer all follow the same edits.
    private static let edits: [(time: Double, column: Int, row: Int)] = [
        (0, 0, 0), (0.11, 2, 2), (0.23, 3, 1), (0.35, 4, 2), (0.47, 5, 1),
    ]

    private static func cell(_ column: Int, _ row: Int) -> CGRect {
        let y = row == 0 ? 55 : 78 + (row - 1) * 38
        return CGRect(
            x: column == 0 ? 22 : 100 + (column - 1) * 52, y: y,
            width: column == 0 ? 78 : 52, height: row == 0 ? 23 : 38)
    }

    private static func chartPoint(_ index: Int) -> CGPoint {
        CGPoint(x: 24 + 78 * CGFloat(index), y: 166 - CGFloat(totals[index]) / 39)
    }

    static func target(_ progress: Double) -> CGPoint {
        var point = CGPoint(x: 63, y: 67)
        for edit in edits.dropFirst() {
            let rect = cell(edit.column, edit.row)
            let next = CGPoint(x: rect.midX + 9, y: rect.midY + 4)
            if progress < edit.time {
                return FlightData.move(point, next, FlightData.ease(progress, edit.time - 0.085, edit.time))
            }
            point = next
        }
        if progress < 0.65 {
            return FlightData.move(point, button, FlightData.ease(progress, 0.51, 0.60))
        }
        let label = CGPoint(x: 104, y: 44)
        if progress < 0.78 {
            return FlightData.move(button, label, FlightData.ease(progress, 0.65, 0.78))
        }
        return FlightData.move(label, chartPoint(4), FlightData.ease(progress, 0.79, 0.99))
    }

    var body: some View {
        Canvas(opaque: true) { context, size in
            context.flightBox(CGRect(origin: .zero, size: size), .white)
            if progress < 0.65 {
                table(in: context)
            } else {
                chart(in: context)
            }
        }.frame(width: 360, height: 206)
    }

    private var weekdays: [String] {
        [
            L10n.text("周一", "Mon"), L10n.text("周二", "Tue"), L10n.text("周三", "Wed"),
            L10n.text("周四", "Thu"), L10n.text("周五", "Fri"),
        ]
    }

    private func table(in context: GraphicsContext) {
        let letters = ["A", "B", "C", "D", "E", "F"]
        let rows = [
            [L10n.text("来源", "Source")] + weekdays,
            [L10n.text("自然新增", "Organic"), "1,140", "1,740", "1,380", "2,210", "3,060"],
            [L10n.text("广告投放", "Paid"), "320", "530", "450", "750", "900"],
            [L10n.text("新增用户", "New users"), "1,460", "2,270", "1,830", "2,960", "3,960"],
        ]
        let active = Self.edits.last { progress >= $0.time } ?? Self.edits[0]
        let selected = Self.cell(active.column, active.row)
        context.flightLabel(letters[active.column] + String(active.row + 1), 23, 17, weight: .medium)
        context.flightLabel("ƒx", 62, 17, size: 15, color: FlightData.muted)
        context.flightLabel(rows[active.row][active.column], 86, 17, size: 13, anchor: .leading)
        for x in [45, 77] {
            context.flightBox(CGRect(x: x, y: 5, width: 1, height: 24), FlightData.grid)
        }
        context.flightBox(CGRect(x: 301, y: 3, width: 53, height: 27), Self.green, radius: 5)
        for (i, height) in [10, 18, 7].enumerated() {
            context.flightBox(CGRect(x: 309 + i * 8, y: 24 - height, width: 5, height: height), .white, radius: 1)
        }
        var arrow = Path()
        arrow.move(to: CGPoint(x: 338, y: 14))
        arrow.addLine(to: CGPoint(x: 346, y: 14))
        arrow.addLine(to: CGPoint(x: 342, y: 19))
        arrow.closeSubpath()
        context.fill(arrow, with: .color(.white))

        let silver = Color(white: 0.94)
        context.flightBox(CGRect(x: 0, y: 34, width: 360, height: 21), silver)
        context.flightBox(CGRect(x: 0, y: 55, width: 22, height: 151), silver)
        context.flightBox(CGRect(x: 22, y: 55, width: 338, height: 23), Color(red: 0.86, green: 0.94, blue: 0.9))
        context.flightBox(CGRect(x: 22, y: 154, width: 338, height: 38), Color(red: 0.89, green: 0.94, blue: 1))

        for (row, values) in rows.enumerated() {
            let first = Self.cell(0, row)
            context.flightLabel(String(row + 1), 11, first.midY, size: 11, color: FlightData.muted)
            context.flightBox(CGRect(x: 0, y: first.minY, width: 360, height: 1), FlightData.grid)
            for (column, value) in values.enumerated() {
                let cell = Self.cell(column, row)
                if row == 0 {
                    context.flightLabel(letters[column], cell.midX, 44, size: 11, color: FlightData.muted)
                    context.flightBox(CGRect(x: cell.minX, y: 34, width: 1, height: 172), FlightData.grid)
                }
                if let edit = Self.edits.first(where: { $0.column == column }),
                    edit.row == row || row == 3, progress < edit.time
                {
                    continue
                }
                context.flightLabel(
                    value, cell.midX, cell.midY,
                    size: row == 0 ? 11 : 13, weight: row == 3 || column == 0 || row == 0 ? .semibold : .regular)
            }
        }
        context.flightBox(CGRect(x: 0, y: 192, width: 360, height: 1), FlightData.grid)
        context.flightBox(selected, Self.green.opacity(0.09))
        context.stroke(Path(selected.insetBy(dx: 1.5, dy: 1.5)), with: .color(Self.green), lineWidth: 3)
        context.flightBox(CGRect(x: selected.maxX - 5, y: selected.maxY - 5, width: 7, height: 7), Self.green)
    }

    private func chart(in context: GraphicsContext) {
        let blue = Color(red: 0.04, green: 0.47, blue: 1)
        context.flightLabel(
            L10n.text("云端起飞 · 新增用户", "Liftoff · New users"), 20, 18, size: 13, color: FlightData.muted, anchor: .leading
        )
        context.flightLabel(L10n.text("本周", "This week"), 340, 18, size: 12, color: FlightData.muted, anchor: .trailing)
        context.flightLabel("12,480", 19, 47, size: 30, weight: .bold, anchor: .leading)
        for y in [94, 130, 166] {
            context.flightBox(CGRect(x: 24, y: y, width: 312, height: 1), FlightData.grid.opacity(0.65))
        }
        let points = Self.totals.indices.map { Self.chartPoint($0) }
        for (i, day) in weekdays.enumerated() {
            context.flightLabel(day, points[i].x, 185, size: 12, weight: .medium, color: FlightData.muted)
        }
        var line = Path()
        line.move(to: points[0])
        for point in points.dropFirst() { line.addLine(to: point) }
        var area = line
        area.addLine(to: CGPoint(x: 336, y: 166))
        area.addLine(to: CGPoint(x: 24, y: 166))
        area.closeSubpath()
        var plot = context
        let reveal = FlightData.ease(progress, 0.65, 0.81)
        plot.clip(to: Path(CGRect(x: 14, y: 54, width: 332 * reveal, height: 118)))
        plot.fill(area, with: .color(blue.opacity(0.12)))
        plot.stroke(line, with: .color(blue), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
        for point in points {
            plot.fill(
                Path(ellipseIn: CGRect(x: point.x - 5.5, y: point.y - 5.5, width: 11, height: 11)), with: .color(blue))
        }
    }
}
