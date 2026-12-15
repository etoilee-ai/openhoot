import AppKit
import Foundation
import Testing

@testable import OpenHootViews

@MainActor
struct SelectableMarkdownTests {
    @Test func aResultBecomesOneTextSoOneDragSelectsAcrossItsBlocks() {
        let source = """
            # 结果
            读取了 **600** 条，见[报告](report.md)。

            - 上海
              - 浦东
            1. 第一

            | 地区 | 税额 |
            | --- | --- |
            | 广东 | 1,200 |
            """
        let text = MarkdownText.attributed(MarkdownBlock.parse(source))
        #expect(
            text.string == "结果\n读取了 600 条，见报告。\n•\t上海\n•\t浦东\n1.\t第一\n地区\n税额\n广东\n1,200")
        let link = (text.string as NSString).range(of: "报告")
        #expect(
            text.attribute(.link, at: link.location, effectiveRange: nil) as? URL
                == URL(string: "report.md"))
        // Table cells are blocks of one table, numbers on the right.
        let amount = (text.string as NSString).range(of: "1,200")
        let style = text.attribute(.paragraphStyle, at: amount.location, effectiveRange: nil)
        let cell = (style as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock
        #expect(cell?.table.numberOfColumns == 2 && cell?.startingRow == 1)
        #expect((style as? NSParagraphStyle)?.alignment == .right)
    }
}
