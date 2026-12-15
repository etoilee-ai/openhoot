import AppKit
import SwiftUI

/// A markdown result in the main window as one text view, so a drag selects across paragraphs,
/// list items and table cells and ⌘C copies the selection (owner 2026-12-04). SwiftUI's selectable
/// `Text` stops at its own edge, and each block was its own `Text`.
struct SelectableMarkdown: NSViewRepresentable {
    let blocks: [MarkdownBlock]
    /// Where a clicked link goes, the same as for the island's `MarkdownView`.
    let open: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextView {
        // TextKit 1: tables are `NSTextTable` blocks, which TextKit 2 does not lay out.
        let view = NSTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.isAutomaticLinkDetectionEnabled = false
        view.linkTextAttributes = [
            .foregroundColor: MarkdownText.accent, .cursor: NSCursor.pointingHand,
        ]
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        context.coordinator.open = open
        // Setting the same text again would drop what the person has selected.
        guard context.coordinator.blocks != blocks else { return }
        context.coordinator.blocks = blocks
        view.textStorage?.setAttributedString(MarkdownText.attributed(blocks))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NSTextView, context: Context)
        -> CGSize?
    {
        guard let width = proposal.width, width.isFinite, width > 0,
            let container = view.textContainer, let layout = view.layoutManager
        else { return nil }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var blocks: [MarkdownBlock]?
        var open: (URL) -> Void = { _ in }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) else {
                return false
            }
            open(url)
            return true
        }
    }
}

/// The main window's markdown as one attributed string, styled like the SwiftUI blocks it replaces.
enum MarkdownText {
    static let ink = NSColor(MainTheme.text)
    static let muted = NSColor(MainTheme.muted)
    static let accent = NSColor(MainTheme.accent)
    private static let surface = NSColor(MainTheme.hover)
    private static let hairline = NSColor(MainTheme.line)
    private static let done = NSColor(MainTheme.done)

    private static let size: CGFloat = 14
    private static let lineSpacing: CGFloat = 6
    private static let blockSpacing: CGFloat = 8
    private static let indent: CGFloat = 14
    private static let markWidth: CGFloat = 20

    static func attributed(_ blocks: [MarkdownBlock]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            let last = index == blocks.count - 1
            switch block {
            case .heading(let text):
                let style = paragraph(before: 4)
                result.append(
                    inline(text, font: .systemFont(ofSize: 13, weight: .medium), color: muted),
                    style: style, last: last)
            case .paragraph(let text):
                result.append(inline(text), style: paragraph(), last: last)
            case .item(let mark, let text, let depth):
                let (line, style) = item(mark, text, depth: depth)
                result.append(line, style: style, last: last)
            case .quote(let text):
                // Inside a box the block's margin, not the paragraph's, spaces it from what follows.
                let style = paragraph(spacing: 0)
                style.textBlocks = [box(padding: 6)]
                result.append(inline(text, color: muted), style: style, last: last)
            case .code(let text):
                // Every line is its own paragraph; one shared block draws them as one box.
                let block = box(padding: 10)
                let lines = text.components(separatedBy: "\n")
                for (line, content) in lines.enumerated() {
                    let style = paragraph(spacing: 0)
                    style.lineSpacing = 3
                    style.textBlocks = [block]
                    result.append(
                        NSAttributedString(
                            string: content,
                            attributes: [
                                .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
                                .foregroundColor: ink,
                            ]), style: style, last: last && line == lines.count - 1)
                }
            case .table(let header, let rows):
                result.append(table(header: header, rows: rows, last: last))
            case .rule:
                let style = paragraph()
                let line = NSTextBlock()
                line.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                line.setBorderColor(hairline, for: .maxY)
                style.textBlocks = [line]
                result.append(
                    NSAttributedString(
                        string: " ", attributes: [.font: NSFont.systemFont(ofSize: 2)]),
                    style: style, last: last)
            }
        }
        return result
    }

    private static func paragraph(before: CGFloat = 0, spacing: CGFloat = blockSpacing)
        -> NSMutableParagraphStyle
    {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacing = spacing
        style.paragraphSpacingBefore = before
        return style
    }

    private static func box(padding: CGFloat) -> NSTextBlock {
        let block = NSTextBlock()
        block.backgroundColor = surface
        block.setWidth(padding, type: .absoluteValueType, for: .padding)
        block.setWidth(blockSpacing, type: .absoluteValueType, for: .margin, edge: .maxY)
        return block
    }

    private static func item(_ mark: MarkdownBlock.Mark, _ text: String, depth: Int)
        -> (NSAttributedString, NSParagraphStyle)
    {
        let start = CGFloat(depth) * indent
        let style = paragraph(spacing: 4)
        style.firstLineHeadIndent = start
        style.headIndent = start + markWidth
        style.tabStops = [NSTextTab(textAlignment: .left, location: start + markWidth)]
        let marker: NSAttributedString
        switch mark {
        case .bullet:
            marker = NSAttributedString(
                string: "•", attributes: [.font: font(), .foregroundColor: muted])
        case .checked:
            marker = NSAttributedString(
                string: "✓", attributes: [.font: font(weight: .semibold), .foregroundColor: done])
        case .unchecked:
            marker = NSAttributedString(
                string: "○", attributes: [.font: font(), .foregroundColor: muted])
        case .number(let digits):
            marker = NSAttributedString(
                string: "\(digits).",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular),
                    .foregroundColor: muted,
                ])
        }
        let line = NSMutableAttributedString(attributedString: marker)
        line.append(NSAttributedString(string: "\t", attributes: [.font: font()]))
        line.append(inline(text))
        return (line, style)
    }

    /// Numbers line up on the right with fixed-width digits, as the SwiftUI table did.
    private static func table(header: [String], rows: [[String]], last: Bool) -> NSAttributedString {
        let numeric = header.indices.map { column in
            !rows.isEmpty
                && rows.allSatisfy {
                    column >= $0.count || $0[column].isEmpty || MarkdownBlock.isNumericCell($0[column])
                }
        }
        let content = ([header] + rows).enumerated().map { row, cells in
            header.indices.map { column in
                let value = column < cells.count ? cells[column] : ""
                return row == 0
                    ? inline(value, font: .systemFont(ofSize: 11, weight: .medium), color: muted)
                    : inline(
                        value, font: .monospacedDigitSystemFont(ofSize: size, weight: .regular))
            }
        }
        // The column with the longest text takes the slack: a label column beside numbers, the
        // prose column in a comparison. The others stay as narrow as their content.
        let longest = header.indices.map { column in
            rows.map { column < $0.count ? $0[column].count : 0 }.max() ?? 0
        }
        let flexible = header.indices.filter { !numeric[$0] }.max { longest[$0] < longest[$1] } ?? 0
        let natural = header.indices.map { column in
            ceil(content.map { $0[column].size().width }.max() ?? 0)
        }
        let table = NSTextTable()
        table.numberOfColumns = header.count
        table.layoutAlgorithm = .automaticLayoutAlgorithm
        table.collapsesBorders = true
        table.setContentWidth(100, type: .percentageValueType)
        let result = NSMutableAttributedString()
        for (row, cells) in content.enumerated() {
            for column in header.indices {
                let cell = NSTextTableBlock(
                    table: table, startingRow: row, rowSpan: 1, startingColumn: column,
                    columnSpan: 1)
                // Margins on a table or its cells are not laid out; the borderless last row's
                // padding spaces the table from what follows.
                let end = row == rows.count && !last ? blockSpacing : 0
                cell.setWidth(6, type: .absoluteValueType, for: .padding, edge: .minY)
                cell.setWidth(6 + end, type: .absoluteValueType, for: .padding, edge: .maxY)
                cell.setWidth(
                    column == 0 ? 0 : 8, type: .absoluteValueType, for: .padding, edge: .minX)
                cell.setWidth(
                    column == header.count - 1 ? 0 : 8, type: .absoluteValueType, for: .padding,
                    edge: .maxX)
                if column != flexible {
                    cell.setValue(natural[column], type: .absoluteValueType, for: .width)
                }
                if row < rows.count {
                    cell.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                    cell.setBorderColor(row == 0 ? hairline : surface, for: .maxY)
                }
                let style = NSMutableParagraphStyle()
                style.lineSpacing = 2
                style.alignment = numeric[column] ? .right : .left
                style.textBlocks = [cell]
                let paragraph = NSMutableAttributedString(attributedString: cells[column])
                // Every cell ends its paragraph, except the very end of the text.
                if !(last && row == rows.count && column == header.count - 1) {
                    paragraph.append(NSAttributedString(string: "\n"))
                }
                paragraph.addAttribute(
                    .paragraphStyle, value: style,
                    range: NSRange(location: 0, length: paragraph.length))
                result.append(paragraph)
            }
        }
        return result
    }

    private static func font(weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }

    /// Bold, italic, code spans and links; anything unparseable is shown as written.
    static func inline(_ source: String, font base: NSFont = font(), color: NSColor = ink)
        -> NSAttributedString
    {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: source, options: options) else {
            return NSAttributedString(
                string: source, attributes: [.font: base, .foregroundColor: color])
        }
        let result = NSMutableAttributedString()
        for run in parsed.runs {
            var attributes: [NSAttributedString.Key: Any] = [.font: base, .foregroundColor: color]
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                attributes[.font] = NSFont.monospacedSystemFont(
                    ofSize: base.pointSize - 2, weight: .regular)
            } else if intent.contains(.stronglyEmphasized) {
                attributes[.font] = NSFont.systemFont(ofSize: base.pointSize, weight: .semibold)
            } else if intent.contains(.emphasized) {
                attributes[.font] = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
            }
            if let link = run.link { attributes[.link] = link }
            result.append(
                NSAttributedString(
                    string: String(parsed[run.range].characters), attributes: attributes))
        }
        return result
    }
}

extension NSMutableAttributedString {
    /// One block: its own paragraph, ended with a newline unless it is the last.
    fileprivate func append(_ block: NSAttributedString, style: NSParagraphStyle?, last: Bool) {
        let paragraph = NSMutableAttributedString(attributedString: block)
        if !last {
            paragraph.append(
                NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 14)])
            )
        }
        if let style {
            paragraph.addAttribute(
                .paragraphStyle, value: style, range: NSRange(location: 0, length: paragraph.length)
            )
        }
        append(paragraph)
    }
}
