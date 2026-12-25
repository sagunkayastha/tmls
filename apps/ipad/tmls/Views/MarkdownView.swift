import SwiftUI

/// Claude's Markdown, which [`ChatPreparer`] has read already: drawing a long chat does no work twice
struct MarkdownView: View {
    @Environment(\.theme) private var theme
    let blocks: [MarkdownBlock]
    @Environment(\.codeType) private var codeType
    @Environment(\.roomy) private var roomy

    var body: some View {
        VStack(alignment: .leading, spacing: roomy ? 16 : 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case let .paragraph(text):
                    Text(text)
                case let .heading(level, text):
                    Text(text).font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                case let .item(depth, mark, text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(mark).foregroundStyle(.secondary).monospacedDigit()
                        Text(text)
                    }
                    .padding(.leading, CGFloat(depth) * 18)
                case let .quote(text):
                    Text(text)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 3) }
                case let .table(rows):
                    TableView(rows: rows)
                case let .code(text):
                    ScrollView(.horizontal) {
                        Text(text).font(.callout.monospaced()).lineSpacing(roomy ? 4 : 0).dynamicTypeSize(codeType).padding(12)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.code.colour, in: .rect(cornerRadius: 14))
                }
            }
        }
        .lineSpacing(roomy ? 7 : 0)
        .textSelection(.enabled)
    }
}

private struct TableView: View {
    @Environment(\.theme) private var theme
    let rows: [[AttributedString]]

    var body: some View {
        // Sideways only when it is too wide
        ViewThatFits(in: .horizontal) {
            grid(cell: nil)
            ScrollView(.horizontal) { grid(cell: 280) }
        }
        .background(theme.code.colour, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("table")
    }

    private func grid(cell most: CGFloat?) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { at, row in
                if at > 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, text in
                        Text(text)
                            .fontWeight(at == 0 ? .semibold : nil)
                            .fixedSize(horizontal: most == nil, vertical: true)
                            .frame(maxWidth: most, alignment: .leading)
                    }
                }
            }
        }
        .font(.callout)
        .padding(12)
    }
}

/// Paragraphs, headings, lists, quotes, code and tables. Inline marks are Apple's own Markdown.
enum MarkdownBlock: Equatable, Sendable {
    case paragraph(AttributedString)
    case heading(Int, AttributedString)
    case item(depth: Int, mark: String, AttributedString)
    case quote(AttributedString)
    case code(AttributedString)
    /// Rows of cells; the first row is the head
    case table([[AttributedString]])

    private static func inline(_ text: String) -> AttributedString {
        FileLink.added(to: (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text))
    }

    /// A table has a line of dashes under its head; other lines with bars keep their columns only in
    /// a fixed-width font
    private static func tableBlock(_ lines: [String]) -> MarkdownBlock {
        let rows = lines.map { line in
            // A bar inside a cell is written \|
            line.replacingOccurrences(of: "\\|", with: "\u{1}").split(separator: "|", omittingEmptySubsequences: false).dropFirst()
                .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{1}", with: "|") }
        }
        guard rows.count > 1, rows[1].contains(where: { $0.contains("-") }), rows[1].allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) else {
            return .code(plain(lines))
        }
        let width = rows[0].last == "" ? rows[0].count - 1 : rows[0].count
        return .table(([rows[0]] + rows.dropFirst(2)).map { row in (0..<width).map { $0 < row.count ? inline(row[$0]) : AttributedString() } })
    }

    private static func plain(_ lines: [String]) -> AttributedString {
        FileLink.added(to: AttributedString(lines.joined(separator: "\n")))
    }

    static func blocks(of text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var code: [String]?
        var table: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(inline(paragraph.joined(separator: "\n")))) }
            if !table.isEmpty { blocks.append(tableBlock(table)) }
            (paragraph, table) = ([], [])
        }
        for line in text.components(separatedBy: "\n") {
            let bare = line.trimmingCharacters(in: .whitespaces)
            if bare.hasPrefix("```") {
                if let lines = code {
                    blocks.append(.code(plain(lines)))
                    code = nil
                } else {
                    flush()
                    code = []
                }
            } else if code != nil {
                code?.append(line)
            } else if bare.isEmpty {
                flush()
            } else if bare.hasPrefix("|") {
                if table.isEmpty { flush() }
                table.append(bare)
            } else if let heading = bare.wholeMatch(of: /(#{1,6}) +(.+)/) {
                flush()
                blocks.append(.heading(heading.1.count, inline(String(heading.2))))
            } else if let item = line.wholeMatch(of: /( *)([-*+]|\d+[.)]) +(.+)/) {
                flush()
                let mark = String(item.2)
                blocks.append(.item(depth: item.1.count / 2, mark: "-*+".contains(mark) ? "•" : mark, inline(String(item.3))))
            } else if bare.hasPrefix(">") {
                flush()
                blocks.append(.quote(inline(bare.dropFirst().trimmingCharacters(in: .whitespaces))))
            } else {
                if !table.isEmpty { flush() }
                paragraph.append(line)
            }
        }
        // A code block Claude has not finished yet
        if let code { blocks.append(.code(plain(code))) }
        flush()
        return blocks
    }
}
