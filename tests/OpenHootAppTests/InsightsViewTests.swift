import AppKit
import SwiftUI
import Testing

@testable import OpenHootViews

@MainActor
struct InsightsViewTests {
    /// A figure that did not fit would be drawn smaller than the ones beside it.
    @Test func theLongestFiguresFitAtFullSize() {
        let units = [("h", "min", "sec"), ("小时", "分", "秒")]
        for (width, narrow) in [(CGFloat(736), true), (InsightsView.fullSizeWidth, false)] {
            let columns = InsightsFigureRow.widths(in: width)
            #expect(abs(columns.reduce(0, +) - width) < 0.01)
            func fits(_ parts: [(String, String)], _ column: Int) {
                let text = Text(InsightsView.value(parts, narrow: narrow)).lineLimit(1).fixedSize()
                let needed = NSHostingView(rootView: text).fittingSize.width
                let inset = column == 0 ? 0 : InsightsView.figureInset(narrow: narrow)
                let trailing = column == 3 ? 0 : InsightsView.figureTrailing
                #expect(needed <= columns[column] - inset - trailing, "\(parts) in column \(column) of \(width)")
            }
            fits([("288", "")], 0)
            fits([("1,284", "")], 1)
            for (hour, minute, second) in units {
                fits([("59", minute), ("59", second)], 2)
                fits([("59", minute), ("59", second)], 3)
                fits([("28", hour), ("58", minute)], 2)
                fits([("128", hour), ("58", minute)], 3)
            }
        }
    }
}
