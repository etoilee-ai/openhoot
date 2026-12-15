import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI

/// The subset of markdown that agent results use.
package enum MarkdownBlock: Equatable {
    package enum Mark: Equatable {
        case bullet, checked, unchecked
        case number(String)
    }

    case heading(String)
    case paragraph(String)
    case item(mark: Mark, text: String, depth: Int)
    case quote(String)
    case code(String)
    case table(header: [String], rows: [[String]])
    case rule

    static func isNumericCell(_ cell: String) -> Bool {
        let stripped = cell.filter { !"*_`".contains($0) }
        guard stripped.contains(where: \.isNumber) else { return false }
        return stripped.allSatisfy { $0.isNumber || "+-−.,%‰ $¥€£kKmMwW万亿xX×:/".contains($0) }
    }

    package static func parse(_ source: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var fence: [String]?
        var inTable = false

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }

        for line in source.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let lines = fence {
                    blocks.append(.code(lines.joined(separator: "\n")))
                    fence = nil
                } else {
                    flush()
                    fence = []
                }
                continue
            }
            if fence != nil {
                fence?.append(line)
                continue
            }
            let isTableLine = trimmed.hasPrefix("|") && trimmed.count > 1
            let previousWasTableLine = inTable
            inTable = isTableLine

            if trimmed.isEmpty {
                flush()
            } else if trimmed.hasPrefix("#") {
                flush()
                blocks.append(
                    .heading(
                        String(trimmed.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
            } else if trimmed.count >= 3,
                trimmed.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }),
                Set(trimmed).count == 1
            {
                flush()
                blocks.append(.rule)
            } else if trimmed.hasPrefix(">") {
                flush()
                blocks.append(
                    .quote(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))
            } else if isTableLine {
                flush()
                let cells = trimmed.split(separator: "|", omittingEmptySubsequences: false)
                    .dropFirst()
                    .dropLast()
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                let isSeparator = cells.allSatisfy {
                    !$0.isEmpty && $0.allSatisfy { $0 == "-" || $0 == ":" }
                }
                if previousWasTableLine, case .table(let header, let rows) = blocks.last {
                    if !isSeparator {
                        blocks[blocks.count - 1] = .table(header: header, rows: rows + [cells])
                    }
                } else if !isSeparator {
                    blocks.append(.table(header: cells, rows: []))
                }
            } else if let item = listItem(line) {
                flush()
                blocks.append(item)
            } else {
                paragraph.append(trimmed)
            }
        }
        if let lines = fence { blocks.append(.code(lines.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    private static func listItem(_ line: String) -> MarkdownBlock? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let depth = min(3, indent / 2)
        let body = line.trimmingCharacters(in: .whitespaces)
        for bullet in ["- ", "* ", "+ "] where body.hasPrefix(bullet) {
            let rest = String(body.dropFirst(2))
            if rest.hasPrefix("[x] ") || rest.hasPrefix("[X] ") {
                return .item(mark: .checked, text: String(rest.dropFirst(4)), depth: depth)
            }
            if rest.hasPrefix("[ ] ") {
                return .item(mark: .unchecked, text: String(rest.dropFirst(4)), depth: depth)
            }
            return .item(mark: .bullet, text: rest, depth: depth)
        }
        let digits = body.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 {
            let rest = body.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                return .item(
                    mark: .number(String(digits)), text: String(rest.dropFirst(2)), depth: depth)
            }
        }
        return nil
    }
}

package struct MarkdownView: View {
    package let blocks: [MarkdownBlock]
    package let native: Bool
    package let baseDirectory: URL?
    private let opensLinks: Bool
    @State private var linkError: AppText?
    private var textColor: Color { native ? MainTheme.text : Palette.text }
    private var muted: Color { native ? MainTheme.muted : Palette.muted }
    private var hairline: Color { native ? MainTheme.line : Palette.hairline }
    private var surface: Color { native ? MainTheme.hover : Color.white.opacity(0.06) }

    package init(_ source: String, native: Bool = false, baseDirectory: URL? = nil, opensLinks: Bool = true) {
        self.native = native
        self.baseDirectory = baseDirectory
        self.opensLinks = opensLinks
        blocks = MarkdownBlock.parse(source)
    }

    package var body: some View {
        Group {
            if native {
                // One text view in the main window, so a drag selects across blocks.
                SelectableMarkdown(blocks: blocks) { url in
                    _ = follow(url)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                        view(for: block)
                    }
                }
            }
        }
        .font(.system(size: native ? 14 : 13))
        .lineSpacing(native ? 6 : 4)
        .foregroundStyle(textColor)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(
            \.openURL,
            OpenURLAction { url in
                switch follow(url) {
                case .handled: .handled
                case .ignored: .discarded
                }
            }
        )
        .alert(
            L10n.text("无法打开链接", "Cannot open link"),
            isPresented: Binding(get: { linkError != nil }, set: { if !$0 { linkError = nil } })
        ) {
            Button(L10n.text("关闭", "Close"), role: .cancel) { linkError = nil }
        } message: {
            Text(linkError?.text ?? "")
        }
    }

    private enum LinkOutcome { case handled, ignored }

    /// Only open local files from saved results.
    private func follow(_ url: URL) -> LinkOutcome {
        guard opensLinks else { return .ignored }
        do {
            switch try TaskResultLink.destination(for: url, relativeTo: baseDirectory) {
            case .system:
                return .ignored
            case .fragment:
                // The renderer has no anchor navigation; do not send fragments to macOS
                // or misdiagnose them as invalid file paths.
                return .handled
            case .local(let file):
                Task { @MainActor in
                    do {
                        try await TaskResultLink.openLocal(file)
                    } catch {
                        linkError = AppText(error: error)
                    }
                }
            }
        } catch {
            linkError = AppText(error: error)
        }
        return .handled
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let text):
            Text(inline(text)).font(.system(size: 13, weight: .medium)).foregroundStyle(muted)
                .padding(
                    .top, 4)
        case .paragraph(let text):
            Text(inline(text))
        case .item(let mark, let text, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                markView(mark).frame(width: 13, alignment: .center)
                Text(inline(text)).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(depth) * 14)
            .padding(.vertical, -2)
        case .quote(let text):
            Text(inline(text)).foregroundStyle(muted)
                .padding(.vertical, 6).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .code(let text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text).font(.system(size: 11.5, design: .monospaced)).lineSpacing(3).padding(10)
            }
            .background(surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .table(let header, let rows):
            table(header: header, rows: rows)
        case .rule:
            Rectangle().fill(hairline).frame(height: 1)
        }
    }

    /// Numbers line up on the right with fixed-width digits, so a metric answer reads down its column.
    private func table(header: [String], rows: [[String]]) -> some View {
        let numeric = header.indices.map { column in
            !rows.isEmpty
                && rows.allSatisfy {
                    column >= $0.count || $0[column].isEmpty || MarkdownBlock.isNumericCell($0[column])
                }
        }
        // The column with the longest text takes the slack: a label column beside numbers, the prose
        // column in a comparison. The others stay as narrow as their content.
        let longest = header.indices.map { column in
            rows.map { column < $0.count ? $0[column].count : 0 }.max() ?? 0
        }
        let flexible = header.indices.filter { !numeric[$0] }.max { longest[$0] < longest[$1] } ?? 0
        return Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 0) {
            GridRow {
                ForEach(Array(header.enumerated()), id: \.offset) { column, cell in
                    Text(inline(cell)).font(.system(size: 11, weight: .medium)).foregroundStyle(
                        muted
                    )
                    .gridColumnAlignment(numeric[column] ? .trailing : .leading)
                }
            }
            .padding(.bottom, 6)
            Rectangle().fill(hairline).frame(height: 1).gridCellUnsizedAxes(.horizontal)
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                GridRow {
                    ForEach(Array(header.indices), id: \.self) { column in
                        Text(inline(column < row.count ? row[column] : "")).monospacedDigit()
                            .frame(
                                maxWidth: column == flexible ? .infinity : nil, alignment: .leading)
                    }
                }
                .padding(.vertical, 6)
                if index < rows.count - 1 {
                    Rectangle().fill(surface).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                }
            }
        }
        .lineSpacing(2)
    }

    @ViewBuilder
    private func markView(_ mark: MarkdownBlock.Mark) -> some View {
        switch mark {
        case .bullet: Circle().fill(muted).frame(width: 3.5, height: 3.5).offset(y: -3.5)
        case .checked: StrokeIcon(glyph: .check, color: native ? MainTheme.done : Palette.done)
        case .unchecked: Circle().stroke(muted, lineWidth: 1.2).frame(width: 8, height: 8)
        case .number(let digits):
            Text("\(digits).").foregroundStyle(muted).monospacedDigit().fixedSize()
        }
    }

    /// Bold, italic, code spans and links; anything unparseable is shown as written.
    private func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var parsed = try? AttributedString(markdown: text, options: options) else {
            return AttributedString(text)
        }
        for run in parsed.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                parsed[run.range].font = .system(size: 12, design: .monospaced)
                parsed[run.range].foregroundColor =
                    native ? MainTheme.text : Color.white.opacity(0.8)
            } else if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
                // Bold blooms on black; medium is enough to lead the eye.
                parsed[run.range].inlinePresentationIntent = nil
                parsed[run.range].font = .system(size: 13, weight: .medium)
                parsed[run.range].foregroundColor = native ? MainTheme.text : .white
            }
            if run.link != nil {
                parsed[run.range].foregroundColor =
                    native ? MainTheme.accent : Color(red: 0.4, green: 0.72, blue: 1)
            }
        }
        return parsed
    }
}
