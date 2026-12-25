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
    @Environment(\.dynamicTypeSize) private var size
    let rows: [[AttributedString]]

    var body: some View {
        let floors = longestWords()
        // Sideways only when not even the longest words have room beside each other
        ViewThatFits(in: .horizontal) {
            table(floors)
            ScrollView(.horizontal) { table(floors) }
        }
        .background(theme.code.colour, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("table")
    }

    private func table(_ floors: [CGFloat]) -> some View {
        TableLayout(floors: floors) {
            ForEach(Array(rows.enumerated()), id: \.offset) { at, row in
                ForEach(Array(row.enumerated()), id: \.offset) { _, text in
                    Text(text).fontWeight(at == 0 ? .semibold : nil)
                }
            }
            ForEach(1..<max(rows.count, 1), id: \.self) { _ in Divider() }
        }
        .font(.callout)
        .padding(12)
    }

    /// Of each column. A path may still break: no word asks for more than about 25 letters.
    private func longestWords() -> [CGFloat] {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let points = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize
        let fonts = [UIFont.systemFont(ofSize: points, weight: .bold), .monospacedSystemFont(ofSize: points, weight: .semibold)]
        return (rows.first ?? []).indices.map { column in
            var words: [[Substring]] = [[], []]
            for row in rows {
                for run in row[column].runs {
                    let kind = run.inlinePresentationIntent?.contains(.code) == true ? 1 : 0
                    words[kind] += String(row[column][run.range].characters).split(whereSeparator: \.isWhitespace)
                }
            }
            let widest = zip(words, fonts).flatMap { words, font in
                // The widest is among those with the most letters
                words.sorted { $0.count > $1.count }.prefix(4).map { (String($0) as NSString).size(withAttributes: [.font: font]).width }
            }.max() ?? 0
            return min(ceil(widest) + 2, points * 13)
        }
    }
}

/// The cells row by row, then the lines between the rows. Each row is as high as its highest cell at
/// the width the cell really gets; a Grid took the heights before the text was broken into lines.
private struct TableLayout: Layout {
    /// Of each column, the narrowest it may be
    let floors: [CGFloat]
    private let gap: CGFloat = 18
    private let space: CGFloat = 8

    static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .vertical
        return properties
    }

    struct Cache {
        var ideal: [CGFloat]
        var heights: [CGFloat: [CGFloat]] = [:]
    }

    init(floors: [CGFloat]) { self.floors = floors }

    private func rowCount(_ subviews: Subviews) -> Int { floors.isEmpty ? 0 : (subviews.count + 1) / (floors.count + 1) }
    private var gaps: CGFloat { gap * CGFloat(max(floors.count - 1, 0)) }

    func makeCache(subviews: Subviews) -> Cache {
        let rows = rowCount(subviews)
        return Cache(ideal: floors.indices.map { column in
            (0..<rows).map { ceil(subviews[$0 * floors.count + column].sizeThatFits(.unspecified).width) }.max() ?? 0
        })
    }

    private func width(_ proposal: ProposedViewSize, _ cache: Cache) -> CGFloat {
        let least = TableColumns.least(ideal: cache.ideal, floor: floors) + gaps
        // Without a width: the least, by which ViewThatFits sees whether there is room
        guard let width = proposal.width, width.isFinite else { return least }
        return max(width, least)
    }

    private func heights(_ width: CGFloat, _ subviews: Subviews, _ cache: inout Cache) -> [CGFloat] {
        if let known = cache.heights[width] { return known }
        let columns = TableColumns.widths(ideal: cache.ideal, floor: floors, in: width - gaps)
        let heights = (0..<rowCount(subviews)).map { row in
            columns.indices.map { ceil(subviews[row * columns.count + $0].sizeThatFits(.init(width: columns[$0], height: nil)).height) }.max() ?? 0
        }
        cache.heights[width] = heights
        return heights
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = self.width(proposal, cache)
        let heights = self.heights(width, subviews, &cache)
        return CGSize(width: width, height: heights.reduce(0, +) + 2 * space * CGFloat(max(heights.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let columns = TableColumns.widths(ideal: cache.ideal, floor: floors, in: bounds.width - gaps)
        let heights = self.heights(bounds.width, subviews, &cache)
        var y = bounds.minY
        for (row, height) in heights.enumerated() {
            if row > 0 {
                subviews[heights.count * columns.count + row - 1]
                    .place(at: CGPoint(x: bounds.minX, y: y + space), anchor: .leading, proposal: .init(width: bounds.width, height: nil))
                y += 2 * space
            }
            var x = bounds.minX
            for (column, width) in columns.enumerated() {
                subviews[row * columns.count + column].place(at: CGPoint(x: x, y: y), proposal: .init(width: width, height: height))
                x += width + gap
            }
            y += height
        }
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
