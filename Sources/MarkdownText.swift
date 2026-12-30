import SwiftUI

/// Markdown written on GitHub, as the blocks that are shown one below the other: headings, list
/// items and paragraphs. Foundation parses it; this puts its runs of text together into blocks.
///
/// Pictures are never loaded: only the words that describe one are shown. A link stays a link only
/// if `LinkPolicy` opens its kind of address, and is plain text otherwise.
struct MarkdownBlock: Equatable {
    enum Kind: Equatable {
        case heading(level: Int)
        /// The marker is empty for a further paragraph of the same item. The depth is 1 for a list
        /// that is not inside another.
        case listItem(marker: String, depth: Int)
        case paragraph
    }

    let kind: Kind
    var text: AttributedString

    /// The blocks of a Markdown text. One that cannot be parsed is a single paragraph as it was written.
    static func blocks(in markdown: String) -> [MarkdownBlock] {
        guard let parsed = try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .full)) else {
            return [MarkdownBlock(kind: .paragraph, text: AttributedString(markdown))]
        }
        var blocks: [MarkdownBlock] = []
        var lastItem: Int?
        // All of a block's text has the same intent, which no other block has.
        for (intent, range) in parsed.runs[\.presentationIntent] {
            let parts = intent?.components ?? []
            if parts.contains(where: { $0.kind == .thematicBreak }) { continue }
            let text = shownText(parsed[range])
            if text.characters.allSatisfy(\.isWhitespace) { continue }
            let item = parts.first { if case .listItem = $0.kind { true } else { false } }
            blocks.append(MarkdownBlock(kind: kind(of: parts, isNewItem: item?.identity != lastItem), text: text))
            lastItem = item?.identity
        }
        return blocks
    }

    /// What kind of block the parts around a text make it; they come from the inside out.
    private static func kind(of parts: [PresentationIntent.IntentType], isNewItem: Bool) -> Kind {
        var ordinal: Int?
        var isOrdered: Bool?
        var depth = 0
        for part in parts {
            switch part.kind {
            case .header(level: let level): return .heading(level: level)
            case .listItem(ordinal: let number): ordinal = ordinal ?? number
            case .orderedList, .unorderedList:
                isOrdered = isOrdered ?? (part.kind == .orderedList)
                depth += 1
            default: break
            }
        }
        guard let ordinal else { return .paragraph }
        let marker = isOrdered == true ? "\(ordinal)." : "•"
        return .listItem(marker: isNewItem ? marker : "", depth: depth)
    }

    /// A block's text without HTML tags, which would show as code, and without links the app does not open.
    private static func shownText(_ parsed: AttributedSubstring) -> AttributedString {
        var text = AttributedString()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            if !intent.isDisjoint(with: [.inlineHTML, .blockHTML]) { continue }
            var piece = AttributedString(parsed[run.range])
            piece.presentationIntent = nil
            piece.imageURL = nil
            if let link = run.link, !LinkPolicy.opens(link) { piece.link = nil }
            text += piece
        }
        // Code ends with a line break, which would leave an empty line.
        while text.characters.last?.isNewline == true { text.characters.removeLast() }
        return text
    }
}

/// Shows Markdown from GitHub.
struct MarkdownText: View {
    private let blocks: [MarkdownBlock]

    init(_ markdown: String) { blocks = MarkdownBlock.blocks(in: markdown) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.indices, id: \.self) { index in
                view(of: blocks[index])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func view(of block: MarkdownBlock) -> some View {
        switch block.kind {
        case .heading(level: let level):
            Text(block.text)
                .font(level <= 2 ? .headline : .subheadline.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 4)
        case .listItem(marker: let marker, depth: let depth):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: marker)
                    .frame(minWidth: 12, alignment: .trailing)
                    // A bullet says nothing; a number does.
                    .accessibilityHidden(marker == "•" || marker.isEmpty)
                Text(block.text)
            }
            .padding(.leading, CGFloat(depth - 1) * 18)
        case .paragraph:
            Text(block.text)
        }
    }
}
