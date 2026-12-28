internal import AppKit
internal import FabricRichText

/// The attribute runs of composer text with UTF-16 ranges, read without unsafe APIs.
///
/// `NSAttributedString`'s own run accessors take range out-pointers and stop flags, which strict memory safety
/// counts as unsafe, and FabricUI has no unsafe island (backbone 1.6). The composer instead converts the text it
/// needs (a line, a shortcut window, a single character) to Swift's `AttributedString` under its own attribute
/// scope and walks the runs, counting UTF-16 units as it goes, so every range it hands back is in the units
/// `NSTextStorage` uses. A conversion that fails (an attribute value of an unexpected type, which the composer
/// never writes) yields the text as one unformatted run, so text is never lost.
enum ComposerRuns {
    /// The runs of `text` in `range` (the whole text by default), each with its range in `text`.
    static func runs(of text: NSAttributedString, in range: NSRange? = nil) -> [ComposerRun] {
        let wanted = range ?? NSRange(location: 0, length: text.length)
        guard wanted.length > 0, wanted.location >= 0, wanted.location + wanted.length <= text.length else {
            return []
        }
        let piece = text.attributedSubstring(from: wanted)
        guard let converted = try? AttributedString(piece, including: \.composer) else {
            return [ComposerRun(range: wanted, text: piece.string, format: .plain, paragraph: nil, attachment: .none)]
        }
        var location = wanted.location
        var runs: [ComposerRun] = []
        for run in converted.runs {
            let runText = String(converted[run.range].characters)
            let length = runText.utf16.count
            runs.append(
                ComposerRun(
                    range: NSRange(location: location, length: length), text: runText, format: format(of: run), paragraph: run.composerBlock,
                    attachment: run.composerAttachment ?? .none, beforeCode: run.composerBeforeCode))
            location += length
        }
        return runs
    }

    private struct AddressScope: AttributeScope {
        let address: ComposerAddressAttribute
    }

    /// Look through unrelated style changes without converting fonts, attachments or destinations.
    static func typedAddresses(in text: NSAttributedString, range: NSRange) -> [NSRange] {
        guard range.length > 0, let part = try? AttributedString(text.attributedSubstring(from: range), including: AddressScope.self) else { return [] }
        return part.runs[ComposerAddressAttribute.self].compactMap { marked, span in
            guard marked == true else { return nil }
            let local = NSRange(span, in: part)
            return NSRange(location: range.location + local.location, length: local.length)
        }
    }

    /// The paragraph block of the character at `location`, if `text` has one there.
    static func paragraph(of text: NSAttributedString, at location: Int) -> ComposerParagraph? {
        guard location >= 0, location < text.length else {
            return nil
        }
        return runs(of: text, in: NSRange(location: location, length: 1)).first?.paragraph
    }

    /// The inline format of a converted run.
    private static func format(of run: AttributedString.Runs.Run) -> InlineFormat {
        var styles: Set<InlineStyle> = []
        if let traits = run.composerFont {
            // A heading's face is heavy by itself; Bold is not offered inside one.
            if traits.contains(.bold), !(run.composerBlock?.block).isHeading { styles.insert(.bold) }
            if traits.contains(.italic) { styles.insert(.italic) }
        }
        if let underline = run.composerUnderline, underline != 0 { styles.insert(.underline) }
        if let strike = run.composerStrikethrough, strike != 0 { styles.insert(.strikethrough) }
        if run.composerInlineCode == true { styles.insert(.code) }
        if let shift = run.composerSuperscript {
            if shift > 0 { styles.insert(.superscript) }
            if shift < 0 { styles.insert(.subscript) }
        }
        var format = InlineFormat(styles: styles, link: run.composerLink.flatMap { try? LinkURL($0) })
        format.followsAddress = run.composerAddress == true
        return format
    }
}

/// One run of composer text.
nonisolated struct ComposerRun {
    /// Its UTF-16 range in the text it was read from.
    let range: NSRange
    /// Its characters.
    let text: String
    let format: InlineFormat
    /// The block of its paragraph and its list depth, when it carries one.
    let paragraph: ComposerParagraph?
    /// The attachment it shows, if any.
    let attachment: RunAttachment
    /// Only for edits. The serializer and the formatting bar read the visible format.
    var beforeCode: InlineFormat?
}

nonisolated enum RunAttachment: Sendable, Hashable {
    /// None: the run is text.
    case none
    case pill(PillValue)
    /// A custom emote.
    case emote(EmoteValue)
    /// A link chip: a link whose text is its address.
    case linkChip(LinkURL)
    /// Some other attachment, which the composer never writes and drops when reading.
    case other
}

/// A pill as a value: its target and display text.
nonisolated struct PillValue: Sendable, Hashable {
    /// What the pill points at.
    let target: MentionTarget
    let displayText: String

    /// The document inline the pill stands for.
    var inline: RichInline {
        .mention(target, [.text(displayText)])
    }
}

/// The composer's attribute scope: the standard attributes it reads, as `Sendable` values, plus its own.
///
/// AppKit's scope carries fonts and attachments as objects that are not `Sendable`, which Swift 6 refuses as
/// attribute values; these keys read the same attributes by name and keep only what the composer needs (a font's
/// traits, a pill). The standard ones are read-only: converting back to `NSAttributedString` is never done and
/// throws.
extension AttributeScopes {
    /// The scope `ComposerRuns` converts under.
    nonisolated struct ComposerAttributes: AttributeScope {
        /// `NSFont`, as its traits.
        let composerFont: ComposerFontAttribute
        /// `NSUnderline`.
        let composerUnderline: ComposerUnderlineAttribute
        /// `NSStrikethrough`.
        let composerStrikethrough: ComposerStrikethroughAttribute
        /// `NSSuperScript`.
        let composerSuperscript: ComposerSuperscriptAttribute
        /// `NSAttachment`, as a pill or another attachment.
        let composerAttachment: ComposerAttachmentAttribute
        /// `NSLink`, as its text.
        let composerLink: ComposerLinkAttribute
        let composerAddress: ComposerAddressAttribute
        /// The paragraph's block and depth.
        let composerBlock: ComposerBlockAttribute
        /// The inline-code mark.
        let composerInlineCode: ComposerInlineCodeAttribute
        /// The format masked by code.
        let composerBeforeCode: ComposerBeforeCodeAttribute
    }

    nonisolated var composer: ComposerAttributes.Type { ComposerAttributes.self }
}

/// Dynamic member lookup of the composer's scope on runs.
extension AttributeDynamicLookup {
    /// Looks attributes up in the composer's scope.
    nonisolated subscript<T: AttributedStringKey>(dynamicMember keyPath: KeyPath<AttributeScopes.ComposerAttributes, T>) -> T {
        self[T.self]
    }
}

/// Why a read-only attribute was asked to convert back.
nonisolated enum ComposerAttributeConversion: Error {
    /// The composer never converts runs back to `NSAttributedString`.
    case readOnly
}

/// The traits of a run's font that the composer reads.
nonisolated struct ComposerFontTraits: OptionSet, Sendable, Hashable {
    /// The raw bits.
    let rawValue: Int
    static let bold = ComposerFontTraits(rawValue: 1)
    static let italic = ComposerFontTraits(rawValue: 2)
}

/// `NSFont`, read as bold and italic traits.
nonisolated enum ComposerFontAttribute: ObjectiveCConvertibleAttributedStringKey {
    typealias Value = ComposerFontTraits
    typealias ObjectiveCValue = NSFont
    /// `NSFont`.
    static let name = NSAttributedString.Key.font.rawValue

    /// Never used.
    static func objectiveCValue(for value: ComposerFontTraits) throws -> NSFont {
        throw ComposerAttributeConversion.readOnly
    }

    /// The bold and italic traits of a font.
    static func value(for object: NSFont) throws -> ComposerFontTraits {
        let traits = object.fontDescriptor.symbolicTraits
        var read: ComposerFontTraits = []
        if traits.contains(.bold) { read.insert(.bold) }
        if traits.contains(.italic) { read.insert(.italic) }
        return read
    }
}

/// A numeric attribute read as an integer.
nonisolated protocol ComposerNumberAttribute: ObjectiveCConvertibleAttributedStringKey where Value == Int, ObjectiveCValue == NSNumber {}

/// Reading of numeric attributes.
nonisolated extension ComposerNumberAttribute {
    /// Never used.
    static func objectiveCValue(for value: Int) throws -> NSNumber {
        throw ComposerAttributeConversion.readOnly
    }

    /// The integer of a number.
    static func value(for object: NSNumber) throws -> Int {
        object.intValue
    }
}

/// `NSUnderline`.
nonisolated enum ComposerUnderlineAttribute: ComposerNumberAttribute {
    /// The style bits.
    typealias Value = Int
    typealias ObjectiveCValue = NSNumber
    /// `NSUnderline`.
    static let name = NSAttributedString.Key.underlineStyle.rawValue
}

/// `NSStrikethrough`.
nonisolated enum ComposerStrikethroughAttribute: ComposerNumberAttribute {
    /// The style bits.
    typealias Value = Int
    typealias ObjectiveCValue = NSNumber
    /// `NSStrikethrough`.
    static let name = NSAttributedString.Key.strikethroughStyle.rawValue
}

/// `NSSuperScript`.
nonisolated enum ComposerSuperscriptAttribute: ComposerNumberAttribute {
    /// The shift: positive for superscript, negative for subscript.
    typealias Value = Int
    typealias ObjectiveCValue = NSNumber
    /// `NSSuperScript`.
    static let name = NSAttributedString.Key.superscript.rawValue
}

/// `NSAttachment`, read as a pill or as some other attachment.
nonisolated enum ComposerAttachmentAttribute: ObjectiveCConvertibleAttributedStringKey {
    /// The attachment's kind.
    typealias Value = RunAttachment
    typealias ObjectiveCValue = NSTextAttachment
    /// `NSAttachment`.
    static let name = NSAttributedString.Key.attachment.rawValue

    /// Never used.
    static func objectiveCValue(for value: RunAttachment) throws -> NSTextAttachment {
        throw ComposerAttributeConversion.readOnly
    }

    /// A pill's target and text, or `other`.
    static func value(for object: NSTextAttachment) throws -> RunAttachment {
        if let emote = object as? EmoteAttachment {
            return .emote(emote.value)
        }
        if let chip = object as? LinkChipAttachment {
            return .linkChip(chip.url)
        }
        guard let pill = object as? PillAttachment else {
            return .other
        }
        return .pill(PillValue(target: pill.target, displayText: pill.displayText))
    }
}

/// `NSLink`, read as its text, whether the value is a URL or a string.
nonisolated enum ComposerLinkAttribute: ObjectiveCConvertibleAttributedStringKey {
    /// The link text.
    typealias Value = String
    /// A URL or a string.
    typealias ObjectiveCValue = NSObject
    /// `NSLink`.
    static let name = NSAttributedString.Key.link.rawValue

    /// Never used.
    static func objectiveCValue(for value: String) throws -> NSObject {
        throw ComposerAttributeConversion.readOnly
    }

    /// The text of a URL or string value; anything else is no link.
    static func value(for object: NSObject) throws -> String {
        switch object {
        case let url as NSURL: url.absoluteString ?? ""
        case let string as NSString: string as String
        default: ""
        }
    }
}

/// The `composerBlock` attribute as an `AttributedString` key.
nonisolated enum ComposerBlockAttribute: ObjectiveCConvertibleAttributedStringKey {
    /// The block and its depth.
    typealias Value = ComposerParagraph
    /// Its object form in `NSAttributedString`.
    typealias ObjectiveCValue = ComposerBlockMarker
    /// The attribute name, as `NSAttributedString.Key.composerBlock`.
    static let name = NSAttributedString.Key.composerBlock.rawValue

    static func objectiveCValue(for value: ComposerParagraph) throws -> ComposerBlockMarker {
        ComposerBlockMarker(value)
    }

    static func value(for object: ComposerBlockMarker) throws -> ComposerParagraph {
        object.paragraph
    }
}

/// The `composerInlineCode` attribute as an `AttributedString` key.
nonisolated enum ComposerInlineCodeAttribute: ObjectiveCConvertibleAttributedStringKey {
    /// Whether the run is inline code.
    typealias Value = Bool
    /// Its object form in `NSAttributedString`.
    typealias ObjectiveCValue = NSNumber
    /// The attribute name, as `NSAttributedString.Key.composerInlineCode`.
    static let name = NSAttributedString.Key.composerInlineCode.rawValue

    /// The number of a flag.
    static func objectiveCValue(for value: Bool) throws -> NSNumber {
        NSNumber(value: value)
    }

    /// The flag of a number.
    static func value(for object: NSNumber) throws -> Bool {
        object.boolValue
    }
}

/// The original format attached to a run when it is turned into code.
nonisolated final class ComposerBeforeCode: NSObject {
    let format: InlineFormat

    init(_ format: InlineFormat) {
        self.format = format
    }
}

/// Reads the original styles without applying them to the visible code.
nonisolated enum ComposerBeforeCodeAttribute: ObjectiveCConvertibleAttributedStringKey {
    typealias Value = InlineFormat
    typealias ObjectiveCValue = ComposerBeforeCode
    static let name = NSAttributedString.Key.composerBeforeCode.rawValue

    static func objectiveCValue(for value: InlineFormat) throws -> ComposerBeforeCode {
        ComposerBeforeCode(value)
    }

    static func value(for object: ComposerBeforeCode) throws -> InlineFormat {
        object.format
    }
}

nonisolated enum ComposerAddressAttribute: ObjectiveCConvertibleAttributedStringKey {
    typealias Value = Bool
    typealias ObjectiveCValue = NSNumber
    static let name = NSAttributedString.Key.composerAddress.rawValue
    static func objectiveCValue(for value: Bool) throws -> NSNumber { NSNumber(value: value) }
    static func value(for object: NSNumber) throws -> Bool { object.boolValue }
}
