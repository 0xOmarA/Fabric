package import FabricCore

/// A character style an inline element applies.
package enum InlineStyle: Sendable, Hashable, CaseIterable {
    /// `b`, `strong`.
    case bold
    /// `i`, `em`.
    case italic
    /// `u`.
    case underline
    /// `s`, `del`.
    case strikethrough
    /// `sup`.
    case superscript
    /// `sub`.
    case `subscript`
    /// `code` outside `pre`.
    case code

    /// The tag `HTMLSerializer` writes for the style.
    package var tagName: String {
        switch self {
        case .bold: "strong"
        case .italic: "em"
        case .underline: "u"
        case .strikethrough: "del"
        case .superscript: "sup"
        case .subscript: "sub"
        case .code: "code"
        }
    }
}

/// The colours a `span` (or deprecated `font`) declares through `data-mx-color` and `data-mx-bg-color`.
///
/// At least one colour is present by construction: a span with neither is not coloured at all.
package enum TextColors: Sendable, Hashable {
    /// Only a text colour.
    case foreground(RGBColor)
    /// Only a background colour.
    case background(RGBColor)
    /// Both.
    case both(foreground: RGBColor, background: RGBColor)

    /// The colours of a pair of optional values, or `nil` when neither is given.
    static func from(foreground: RGBColor?, background: RGBColor?) -> TextColors? {
        switch (foreground, background) {
        case (.some(let text), .some(let back)): .both(foreground: text, background: back)
        case (.some(let text), .none): .foreground(text)
        case (.none, .some(let back)): .background(back)
        case (.none, .none): nil
        }
    }

    /// The text colour, when declared.
    package var foregroundColor: RGBColor? {
        switch self {
        case .foreground(let color), .both(let color, _): color
        case .background: nil
        }
    }

    /// The background colour, when declared.
    package var backgroundColor: RGBColor? {
        switch self {
        case .background(let color), .both(_, let color): color
        case .foreground: nil
        }
    }
}

/// An sRGB colour written `#RRGGBB`, the only colour form the spec allows in `data-mx-color`.
package struct RGBColor: Sendable, Hashable {
    /// Red.
    package let red: UInt8
    /// Green.
    package let green: UInt8
    /// Blue.
    package let blue: UInt8

    /// A colour from its components.
    package init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Parses `#` followed by exactly six hexadecimal digits, in either case.
    package init(hex text: String) throws(RichTextValueError) {
        let bytes = Array(text.utf8)
        guard bytes.count == 7, bytes[0] == UInt8(ascii: "#") else {
            throw .invalidColor(text)
        }
        let digits = bytes.dropFirst().compactMap(HTMLBytes.hexValue)
        guard digits.count == 6 else {
            throw .invalidColor(text)
        }
        red = digits[0] << 4 | digits[1]
        green = digits[2] << 4 | digits[3]
        blue = digits[4] << 4 | digits[5]
    }

    /// The colour as `#rrggbb` in lower case.
    package var hexString: String {
        "#" + [red, green, blue].map { byte in
            String(decoding: [HTMLBytes.hexDigit(byte >> 4), HTMLBytes.hexDigit(byte & 0x0F)], as: UTF8.self)
        }.joined()
    }
}

/// The reason a spoiler gives for hiding its content (`data-mx-spoiler="reason"`).
package enum SpoilerReason: Sendable, Hashable {
    /// The attribute is present without a value, or with an empty one.
    case unstated
    /// A non-empty reason.
    case stated(UserText)

    /// The reason an attribute value gives: empty means unstated.
    static func fromAttribute(_ value: String) -> SpoilerReason {
        value.isEmpty ? .unstated : .stated(UserText(value))
    }
}
