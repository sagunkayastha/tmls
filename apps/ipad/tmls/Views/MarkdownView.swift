import SwiftUI

/// Claude's Markdown, which [`ChatPreparer`] has read already: drawing a long chat does no work twice
struct MarkdownView: View {
    let blocks: [MarkdownBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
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
                case let .code(text):
                    ScrollView(.horizontal) {
                        Text(text).font(.callout.monospaced()).padding(12)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.fill.quaternary, in: .rect(cornerRadius: 14))
                }
            }
        }
        .textSelection(.enabled)
    }
}

/// Paragraphs, headings, lists, quotes, code and tables. Inline marks are Apple's own Markdown.
enum MarkdownBlock: Equatable, Sendable {
    case paragraph(AttributedString)
    case heading(Int, AttributedString)
    case item(depth: Int, mark: String, AttributedString)
    case quote(AttributedString)
    case code(AttributedString)

    private static func inline(_ text: String) -> AttributedString {
        FileLink.added(to: (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text))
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
            // A table keeps its columns only in a fixed-width font
            if !table.isEmpty { blocks.append(.code(plain(table))) }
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
