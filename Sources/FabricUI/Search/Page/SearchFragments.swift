internal import FabricCore
internal import FabricRichText

/// A folded search result's message as Slack's result card writes it (`surfaces/search-code-0.png`): each line of its
/// paragraphs, quotes and code blocks one fragment, joined by " … " in one paragraph, code lines as inline code, quote
/// bars dropped; a list stands as its first item with " …" after it when more follows, and tables and rules drop out.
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
                    let lines = code.revealForDisplay().split(separator: "\n").filter { !$0.allSatisfy(\.isWhitespace) }
                    fragments += lines.map { [.styled(.code, [.text(UserText(String($0)))])] }
                case .maths(let source, _):
                    fragments.append([.text(source)])
                case .list(let style, let items):
                    guard let first = items.first else { continue }
                    var item = Joining()
                    item.add(first)
                    guard var line = item.fragments.first else { continue }
                    if items.count > 1 || item.fragments.count > 1 || !item.output.isEmpty {
                        line.append(.text(UserText(" …")))
                    }
                    flush()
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
