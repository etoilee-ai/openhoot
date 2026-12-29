import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Where the days of Home's chart stand: one narrow bar each, the first at the left edge and today's
/// at the right one.
struct DayBars: Equatable {
    /// A bar's width, and the height of a day without a word, which leaves a round dot.
    static let bar: CGFloat = 8
    let count: Int
    let width: CGFloat

    func center(_ index: Int) -> CGFloat {
        guard count > 1 else { return width - Self.bar / 2 }
        return Self.bar / 2 + CGFloat(index) * (width - Self.bar) / CGFloat(count - 1)
    }

    /// The day under the pointer, wherever it is between two bars.
    func nearest(to x: CGFloat) -> Int {
        guard count > 1, width > Self.bar else { return 0 }
        let place = (x - Self.bar / 2) / (width - Self.bar) * CGFloat(count - 1)
        return min(count - 1, max(0, Int(place.rounded())))
    }

    static func height(_ words: Int, most: Int, full: CGFloat) -> CGFloat {
        guard most > 0 else { return bar }
        return max(bar, CGFloat(words) / CGFloat(most) * full)
    }

    /// Today and every seventh day before it have their date below.
    var dated: [Int] { (0..<count).filter { (count - 1 - $0) % 7 == 0 } }

    /// The words over a bar start or end beside it, on the side with more room, and stay in the chart.
    func label(_ index: Int) -> (edge: HorizontalAlignment, inset: CGFloat) {
        let center = center(index)
        return center < width / 2 ? (.leading, max(0, center - 18)) : (.trailing, max(0, width - center - 18))
    }

    /// Centred under its bar unless that would leave the chart.
    func dateAlignment(_ index: Int) -> HorizontalAlignment {
        let center = center(index)
        return center < 24 ? .leading : width - center < 24 ? .trailing : .center
    }
}

/// Words a day for 30 days. The bars grow both ways from the middle; the days in the chosen range are
/// ink and earlier ones pale.
struct HomeChart: View {
    static let height: CGFloat = 184
    let points: [DictationUsage.Point]
    /// The chosen range, in days up to today.
    let range: Int
    let now: Date
    /// The day under the pointer.
    @State var pointed: Int?
    @State private var risen = false
    @ReduceMotion private var reduceMotion

    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { space in
                let bars = DayBars(count: points.count, width: space.size.width)
                ZStack(alignment: .topLeading) {
                    chart(bars)
                    if let pointed, points.indices.contains(pointed) { label(pointed, bars) }
                }
            }
            .frame(height: Self.height)
            GeometryReader { space in dates(DayBars(count: points.count, width: space.size.width)) }
                .frame(height: 16).accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("最近 30 天每天的字数", "Words a day for 30 days"))
    }

    private var most: Int { points.map(\.day.words).max() ?? 0 }

    private func chart(_ bars: DayBars) -> some View {
        let most = most
        return ZStack {
            ForEach(points.indices, id: \.self) { index in
                Capsule().fill(
                    index >= points.count - range || index == pointed ? MainTheme.text : MainTheme.strongLine
                )
                .frame(
                    width: DayBars.bar,
                    height: DayBars.height(points[index].day.words, most: most, full: Self.height)
                )
                // Without a role VoiceOver is not given the value.
                .accessibilityElement().accessibilityAddTraits(.isStaticText)
                .accessibilityLabel(PageText.weekdayAndDay(points[index].date, now: now))
                .accessibilityValue(Self.detail(points[index].day))
                .position(x: bars.center(index), y: Self.height / 2)
            }
        }
        .scaleEffect(y: risen || reduceMotion ? 1 : 0.02)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): pointed = bars.nearest(to: point.x)
            case .ended: pointed = nil
            }
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.45)) { risen = true }
        }
    }

    private func label(_ index: Int, _ bars: DayBars) -> some View {
        let (edge, inset) = bars.label(index)
        let height = DayBars.height(points[index].day.words, most: most, full: Self.height)
        return ChartLabel(
            title: PageText.weekdayAndDay(points[index].date, now: now), detail: Self.detail(points[index].day)
        )
        .padding(edge == .leading ? .leading : .trailing, inset)
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: edge, vertical: .top))
        .offset(y: max(-26, (Self.height - height) / 2 - 30))
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func dates(_ bars: DayBars) -> some View {
        ForEach(bars.dated, id: \.self) { index in
            let alignment = bars.dateAlignment(index)
            let date = Text(
                index == points.count - 1
                    ? L10n.text("今天", "Today") : PageText.day(points[index].date, now: now)
            )
            .font(.system(size: 12)).monospacedDigit().foregroundStyle(MainTheme.muted).fixedSize()
            if alignment == .center {
                date.position(x: bars.center(index), y: 8)
            } else {
                date.frame(
                    maxWidth: .infinity, maxHeight: .infinity,
                    alignment: Alignment(horizontal: alignment, vertical: .center))
            }
        }
    }

    /// `941 words · 28 dictations · 5 min`; the time only where speaking time was kept.
    static func detail(_ day: DictationUsage.Day) -> String {
        guard day.dictations > 0 else { return L10n.text("没有语音输入", "Nothing dictated") }
        var parts = [PageText.words(day.words), PageText.dictations(day.dictations)]
        if day.seconds > 0 { parts.append(PageText.duration(day.seconds)) }
        return parts.joined(separator: " · ")
    }
}
