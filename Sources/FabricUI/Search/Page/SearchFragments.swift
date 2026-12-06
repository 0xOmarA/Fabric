internal import FabricCore
internal import FabricRichText
internal import Foundation

/// A folded search result's message as Slack's result card writes it (`surfaces/search-code-0.png`): each line of its
/// paragraphs, quotes and code blocks one fragment, joined by " … " in one paragraph, code lines as inline code with each
/// run of spaces as one, quote bars dropped; the first list stands as its first item with " …" after it when more follows,
/// later lists drop out, and so do tables and rules.
///
/// ```swift
/// SearchFragments.joined(document)
/// // "Inline code with markup: <div> … // A code block … Plain text after the code block."
/// ```
nonisolated enum SearchFragments {
    /// What joins two fragments.
    static let joiner = " … "

    /// `document` as its fragments, or `document` itself when it is one paragraph already.
    static func joined(_ document: RichDocument) -> RichDocument {
        var joining = Joining()
        joining.add(document.blocks)
        joining.flush()
        return joining.blocks
    }

    /// Collects the fragments and the blocks they make.
    private struct Joining {
        /// The blocks so far.
        var output: [RichBlock] = []
        /// The fragments of the paragraph being made.
        var fragments: [[RichInline]] = []
        /// Where the first list stands in `output`, once it does.
        var listAt: Int?

        /// The joined document.
        var blocks: RichDocument {
            RichDocument(blocks: output)
        }

        /// Adds the fragments of `blocks`.
        mutating func add(_ blocks: [RichBlock]) {
            for block in blocks {
                switch block {
                case .paragraph(let inlines), .heading(_, let inlines):
                    fragments += Self.lines(of: inlines)
                case .details(let summary, let body):
                    fragments += Self.lines(of: summary)
                    add(body)
                case .quote(let inner):
                    add(inner)
                case .codeBlock(_, let code):
                    // A run of spaces reads as one, as the web's whitespace does, so indentation shows as a single space.
                    let lines = code.revealForDisplay().split(separator: "\n").map { $0.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression) }
                        .filter { !$0.allSatisfy(\.isWhitespace) }
                    fragments += lines.map { [.styled(.code, [.text(UserText($0))])] }
                case .maths(let source, _):
                    fragments.append([.text(source)])
                case .list(let style, let items):
                    if let shown = listAt {
                        // Only the first list shows; its line says more follows.
                        if case .list(let firstStyle, let lines) = output[shown], case .paragraph(var line)? = lines.first?.first,
                            line.last != .text(UserText(" …"))
                        {
                            line.append(.text(UserText(" …")))
                            output[shown] = .list(firstStyle, items: [[.paragraph(line)]])
                        }
                        continue
                    }
                    guard let first = items.first else { continue }
                    var item = Joining()
                    item.add(first)
                    guard var line = item.fragments.first else { continue }
                    if items.count > 1 || item.fragments.count > 1 || !item.output.isEmpty {
                        line.append(.text(UserText(" …")))
                    }
                    flush()
                    listAt = output.count
                    output.append(.list(style, items: [[.paragraph(line)]]))
                case .table, .rule:
                    continue
                }
            }
        }

        /// Ends the paragraph being made.
        mutating func flush() {
            guard !fragments.isEmpty else { return }
            var inlines: [RichInline] = []
            for (index, fragment) in fragments.enumerated() {
                if index > 0 {
                    inlines.append(.text(UserText(SearchFragments.joiner)))
                }
                inlines += fragment
            }
            output.append(.paragraph(inlines))
            fragments = []
        }

        /// The lines of `inlines`, split at their line breaks, without the empty ones.
        private static func lines(of inlines: [RichInline]) -> [[RichInline]] {
            var lines: [[RichInline]] = [[]]
            for inline in inlines {
                if inline == .lineBreak {
                    lines.append([])
                } else {
                    lines[lines.count - 1].append(inline)
                }
            }
            return lines.filter { line in !line.isEmpty && !line.allSatisfy { $0 == .text(UserText(" ")) } }
        }
    }
}
