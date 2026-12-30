/// The level of a heading block, `h1` to `h6`.
package enum HeadingLevel: Int, Sendable, Hashable, CaseIterable {
    /// `h1`.
    case one = 1
    /// `h2`.
    case two = 2
    /// `h3`.
    case three = 3
    /// `h4`.
    case four = 4
    /// `h5`.
    case five = 5
    /// `h6`.
    case six = 6

    /// The HTML tag name, `h1` to `h6`.
    package var tagName: String {
        "h\(rawValue)"
    }
}

/// The language of a code block, from a `class="language-*"` on its `code` element.
package enum CodeLanguage: Sendable, Hashable {
    /// No usable language class was given.
    case unspecified
    case named(CodeLanguageName)

    /// The language of a `class` attribute value: the first class that starts with `language-` and names a
    /// valid language; any other class is ignored (spec `instant_messaging.md`, `code`).
    static func fromClassAttribute(_ value: String) -> CodeLanguage {
        let names = value.split(whereSeparator: { HTMLBytes.isWhitespace($0) }).lazy
            .filter { $0.hasPrefix(CodeLanguageName.classPrefix) }
            .compactMap { try? CodeLanguageName(String($0.dropFirst(CodeLanguageName.classPrefix.count))) }
        return names.first.map(CodeLanguage.named) ?? .unspecified
    }
}

/// A code block's language name such as `swift` or `c++`: 1 to 32 ASCII letters, digits or `+ # . _ -`.
///
/// The name only selects highlighting, so anything else (markup, spaces, a 10 KB class) is refused rather
/// than carried into the document and the serialised HTML.
package struct CodeLanguageName: Sendable, Hashable {
    /// The prefix of the class that names a language.
    static let classPrefix = "language-"
    /// The longest accepted name.
    package static let maximumLength = 32

    /// The name as given.
    package let rawValue: String

    /// Validates a language name.
    package init(_ rawValue: String) throws(RichTextValueError) {
        guard (1...Self.maximumLength).contains(rawValue.utf8.count), rawValue.utf8.allSatisfy(Self.isNameByte) else {
            throw .invalidCodeLanguage(rawValue)
        }
        self.rawValue = rawValue
    }

    /// Whether a byte may appear in a language name.
    private static func isNameByte(_ byte: UInt8) -> Bool {
        HTMLBytes.isASCIIAlphanumeric(byte) || Array("+#._-".utf8).contains(byte)
    }
}

/// Whether a list is bulleted or numbered.
package enum ListStyle: Sendable, Hashable {
    /// `ul`.
    case bulleted
    /// `ol`, numbered from `start`.
    case numbered(start: ListStart)
}

/// The first number of a numbered list, from `ol start` (spec v1.18: clients that render `ol` must honour
/// it).
///
/// Bounded to nine digits either way, so the number of the last item of any list (at most 64 KiB of items)
/// is computed without overflow.
package struct ListStart: Sendable, Hashable {
    /// The accepted range.
    package static let range = -999_999_999...999_999_999
    /// A list that starts at one, the default.
    package static let one = ListStart(valid: 1)

    /// The number of the first item.
    package let value: Int

    /// Validates a start number.
    package init(_ value: Int) throws(RichTextValueError) {
        guard Self.range.contains(value) else {
            throw .listStartOutOfRange(value)
        }
        self.value = value
    }

    /// Wraps a number known to be in range.
    private init(valid value: Int) {
        self.value = value
    }

    /// The start an `ol start` attribute declares: an optionally signed decimal integer after leading
    /// whitespace, as HTML's integer parsing reads it; anything unreadable or out of range starts at one.
    static func fromAttribute(_ text: String) -> ListStart {
        let trimmed = text.drop(while: { $0.isASCII && $0.isWhitespace })
        let sign = trimmed.first.flatMap { $0 == "-" || $0 == "+" ? $0 : nil }
        let digits = trimmed.dropFirst(sign == nil ? 0 : 1).prefix(while: { $0.isASCII && $0.isNumber })
        guard !digits.isEmpty, digits.count <= 9, let magnitude = Int(digits) else {
            return .one
        }
        return (try? ListStart(sign == "-" ? -magnitude : magnitude)) ?? .one
    }

    /// Keep the number beside its first word in short summaries.
    func displayMarker(at offset: Int) -> String { "\(number(at: offset)).\u{00a0}" }

    /// The number of the item at `offset` from the first, clamped to the range so a renderer never traps.
    package func number(at offset: Int) -> Int {
        let (sum, overflow) = value.addingReportingOverflow(offset)
        return overflow ? Self.range.upperBound : min(max(sum, Self.range.lowerBound), Self.range.upperBound)
    }
}

/// A table block: optional caption, header rows and body rows.
package struct RichTable: Sendable, Hashable {
    /// The `caption`, when the table has one.
    package let caption: TableCaption
    /// Rows of `thead`.
    package let header: [RichTableRow]
    /// Rows of `tbody`, `tfoot` and rows outside any section.
    package let body: [RichTableRow]

    package init(caption: TableCaption, header: [RichTableRow], body: [RichTableRow]) {
        self.caption = caption
        self.header = header
        self.body = body
    }
}

package enum TableCaption: Sendable, Hashable {
    /// No `caption` element.
    case absent
    /// The caption's content.
    case present([RichInline])
}

/// One `tr`.
package struct RichTableRow: Sendable, Hashable {
    /// The row's `th` and `td` cells in order.
    package let cells: [RichTableCell]

    package init(cells: [RichTableCell]) {
        self.cells = cells
    }
}

/// One `th` or `td`.
package struct RichTableCell: Sendable, Hashable {
    /// Whether the cell is a header cell.
    package let role: TableCellRole
    package let content: [RichBlock]

    package init(role: TableCellRole, content: [RichBlock]) {
        self.role = role
        self.content = content
    }
}

/// The element a table cell came from.
package enum TableCellRole: Sendable, Hashable {
    /// `th`.
    case header
    /// `td`.
    case data
}

/// Why a rich-text value was refused.
package enum RichTextValueError: Error, Sendable, Equatable {
    /// A code language name is empty, too long or has a character outside the allowed set.
    case invalidCodeLanguage(String)
    /// A list start is outside `ListStart.range`.
    case listStartOutOfRange(Int)
    /// A colour is not `#` followed by six hexadecimal digits.
    case invalidColor(String)
}
