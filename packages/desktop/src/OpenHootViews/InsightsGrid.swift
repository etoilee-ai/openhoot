import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Days in a row, and when in the day the words of the last weeks were said.
struct InsightsDays: View {
    let usage: DictationUsage
    let now: Date

    var body: some View {
        let grid = usage.grid(now: now)
        let longest = usage.longestStreak
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                TightText(InsightsText.streak(usage.streak(now: now)), size: 22, tracking: -0.4)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 24)
                if longest > 0 {
                    Text(InsightsText.longest(longest)).monospacedDigit().foregroundStyle(MainTheme.muted)
                }
            }
            .frame(height: 26)
            InsightsGrid(grid: grid).padding(.top, 12)
            HStack(spacing: 24) {
                Text(InsightsText.summary(grid, now: now) ?? "").monospacedDigit()
                Spacer(minLength: 0)
                key
            }
            .font(.system(size: 12)).foregroundStyle(MainTheme.muted).lineLimit(1)
            .frame(height: 15).padding(.top, 10).padding(.leading, InsightsGridLayout.names)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("使用的日子", "Days"))
    }

    private var key: some View {
        HStack(spacing: 8) {
            Text(L10n.text("少", "Less"))
            HStack(spacing: 3) {
                ForEach(InsightsGridPicture.shades.indices, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 3).fill(InsightsGridPicture.shades[level])
                        .frame(width: 11, height: 11)
                }
            }
            Text(L10n.text("多", "More"))
        }
        .fixedSize().accessibilityHidden(true)
    }
}

/// Where each square is: a column for a day, today last, and a row for a part of the day. A narrow
/// window leaves the oldest days out.
struct InsightsGridLayout: Equatable {
    struct Spot: Equatable {
        /// Into the grid's days, also when some are left out.
        let day: Int
        let slot: Int
    }

    static let rows = DictationUsage.slotStarts.count
    /// For the names of the rows, and for the dates.
    static let names: CGFloat = 33
    static let dates: CGFloat = 22
    static let side: CGFloat = 15
    static let step: CGFloat = 18
    static let height = dates + CGFloat(rows) * step - (step - side)

    let width: CGFloat
    let days: Int

    /// The first day that fits.
    var first: Int {
        days - min(days, max(0, Int((width - Self.names + Self.step - Self.side) / Self.step)))
    }

    func square(_ spot: Spot) -> CGRect {
        CGRect(
            x: Self.names + CGFloat(spot.day - first) * Self.step, y: Self.dates + CGFloat(spot.slot) * Self.step,
            width: Self.side, height: Self.side)
    }

    /// The square at a point; nil between squares and beside the grid.
    func spot(at point: CGPoint) -> Spot? {
        let (x, y) = (point.x - Self.names, point.y - Self.dates)
        guard x >= 0, y >= 0 else { return nil }
        let spot = Spot(day: first + Int(x / Self.step), slot: Int(y / Self.step))
        guard spot.day < days, spot.slot < Self.rows, square(spot).contains(point) else { return nil }
        return spot
    }
}

struct InsightsGrid: View {
    let grid: DictationUsage.Grid
    @State private var marked: InsightsGridLayout.Spot?

    var body: some View {
        GeometryReader { space in
            let layout = InsightsGridLayout(width: space.size.width, days: grid.days.count)
            InsightsGridPicture(grid: grid, layout: layout, marked: marked)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard case .active(let point) = phase, let spot = layout.spot(at: point),
                        grid.hasBegun(day: spot.day, slot: spot.slot)
                    else {
                        marked = nil
                        return
                    }
                    marked = spot
                }
        }
        .frame(height: InsightsGridLayout.height)
    }
}

/// The squares with the one under the pointer in ink, and what was said then above it.
struct InsightsGridPicture: View {
    static let shades = [
        MainTheme.soft, MainTheme.strongLine, MainTheme.faint, MainTheme.muted, MainTheme.text,
    ]
    let grid: DictationUsage.Grid
    let layout: InsightsGridLayout
    let marked: InsightsGridLayout.Spot?

    var body: some View {
        Canvas { context, size in
            for day in layout.first..<grid.days.count {
                for slot in 0..<InsightsGridLayout.rows where grid.hasBegun(day: day, slot: slot) {
                    let spot = InsightsGridLayout.Spot(day: day, slot: slot)
                    context.fill(
                        Path(roundedRect: layout.square(spot), cornerRadius: 3.5),
                        with: .color(spot == marked ? MainTheme.text : Self.shades[grid.levels[day][slot]]))
                }
                let date = grid.days[day].date
                guard DictationUsage.calendar.component(.weekday, from: date) == 2 else { continue }
                let label = context.resolve(tick(InsightsText.day(date)))
                let x = layout.square(.init(day: day, slot: 0)).minX
                if x + label.measure(in: size).width <= size.width {
                    context.draw(label, at: CGPoint(x: x, y: 0), anchor: .topLeading)
                }
            }
            for (slot, hour) in [(1, 6), (3, 12), (5, 18)] {
                let name = L10n.text("\(hour) 点", hour == 12 ? "Noon" : hour == 6 ? "6 am" : "6 pm")
                let y = layout.square(.init(day: layout.first, slot: slot)).midY
                context.draw(tick(name), at: CGPoint(x: 0, y: y), anchor: .leading)
            }
        }
        .overlay(alignment: .topLeading) { label }
        .accessibilityLabel(L10n.text("每天什么时候在用语音输入", "When you dictated, day by day"))
        .accessibilityChildren {
            HStack {
                ForEach(layout.first..<grid.days.count, id: \.self) { Text(spoken(grid.days[$0])) }
            }
        }
    }

    private func tick(_ text: String) -> Text {
        Text(text).font(.system(size: 12)).monospacedDigit().foregroundStyle(MainTheme.muted)
    }

    /// It starts near its square, or ends there in the right half, so it never leaves the grid.
    @ViewBuilder private var label: some View {
        if let marked {
            let square = layout.square(marked)
            let left = square.midX < layout.width / 2
            let day = grid.days[marked.day]
            let words = day.day.slots[marked.slot]
            ChartLabel(
                title: "\(InsightsText.weekday(day.date)) · \(InsightsText.slot(marked.slot))",
                detail: words > 0 ? PageText.words(words) : L10n.text("没有语音输入", "Nothing dictated")
            )
            .frame(width: layout.width, alignment: left ? .leading : .trailing)
            .offset(
                x: left ? max(0, square.midX - 18) : -max(0, layout.width - square.midX - 18), y: square.minY - 28
            )
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    /// A day in one sentence: each part of it that has words.
    private func spoken(_ day: DictationUsage.Point) -> String {
        let parts = day.day.slots.enumerated().filter { $0.element > 0 }
            .map { "\(InsightsText.slot($0.offset)) \(PageText.words($0.element))" }
        let said = parts.isEmpty ? [L10n.text("没有语音输入", "Nothing dictated")] : parts
        return ([InsightsText.weekday(day.date)] + said).joined(separator: L10n.text("，", ", "))
    }
}
