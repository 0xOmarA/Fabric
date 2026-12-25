internal import FabricCore

/// Slack's composer conversions besides the Markdown marks (`MarkdownShortcuts`): `:name:` becomes its emoji when the
/// closing colon is typed, straight quotes become curly ones, and a typed web or mail address becomes a link when the
/// space after it is typed, or when the message is sent. Pure functions over UTF-16 offsets, as `NSTextStorage` counts.
///
/// ```swift
/// ComposerTypingRules.shortcode(endingIn: "party :tada:")      // (6..<12, "tada")
/// ComposerTypingRules.curlyQuote("\"", after: " ")              // "“"
/// ```
package enum ComposerTypingRules {
    /// The longest `:name:` looked for, colons included.
    package static let longestShortcode = 64

    /// The `:name:` that ends `text`, which ends with the colon just typed: its UTF-16 range in `text` and the name. The
    /// opening colon follows no letter or digit, so a time such as `12:30:` stays as typed.
    package static func shortcode(endingIn text: String) -> (range: Range<Int>, name: String)? {
        let units = Array(text.utf16)
        let colon = UInt16(UInt8(ascii: ":"))
        guard units.count >= 3, units.last == colon else {
            return nil
        }
        var index = units.count - 2
        while index >= 0, units.count - index <= longestShortcode {
            let unit = units[index]
            if unit == colon {
                guard index < units.count - 2, index == 0 || !isASCIIAlphanumeric(units[index - 1]) else {
                    return nil
                }
                let name = String(decoding: units[(index + 1)..<(units.count - 1)], as: UTF16.self)
                return (index..<units.count, name)
            }
            guard isNameUnit(unit) else {
                return nil
            }
            index -= 1
        }
        return nil
    }

    /// The curly form of `typed`, a straight `"` or `'`, after `previous` (nil at a line's start): an opening quote at
    /// the start, after a space or an opening bracket or quote, a closing quote (an apostrophe) after anything else.
    package static func curlyQuote(_ typed: Character, after previous: Character?) -> String {
        let opens = previous.map { $0.isWhitespace || "([{“‘<-–—/".contains($0) } ?? true
        switch typed {
        case "\"": return opens ? "“" : "”"
        case "'": return opens ? "‘" : "’"
        default: return String(typed)
        }
    }

    /// The address that ends `word` (the text before a typed space, back to the previous space): its UTF-16 range in
    /// `word` and its link. A web address as the link scanner reads it, so trailing punctuation stays out, or a mail
    /// address, which links to `mailto:`.
    package static func typedAddress(endingIn word: String) -> (range: Range<Int>, url: LinkURL)? {
        let length = word.utf16.count
        for match in LinkScanner.matches(in: word) {
            guard case .link(let url) = match.kind else { continue }
            let end = word.utf16.distance(from: word.startIndex, to: match.range.upperBound)
            let start = word.utf16.distance(from: word.startIndex, to: match.range.lowerBound)
            if end == length || isTrailingPunctuation(word.utf16.dropFirst(end)) {
                return (start..<end, url)
            }
        }
        return mailAddress(endingIn: word)
    }

    /// Unlike a word in a sentence, the Link field must match in full. Keep
    /// explicit schemes intact. Only supply a scheme we can show before Save.
    package static func linkAddress(_ input: String) -> (url: LinkURL, inferred: Bool)? {
        let text = input.trimmingASCIIWhitespace()
        if let url = try? LinkURL(text) { return (url, false) }
        guard !text.isEmpty, !text.contains(":"), !text.contains("\\"),
            text.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { return nil }

        if let at = text.firstIndex(of: "@") {
            let local = text[..<at]
            guard !local.contains("%"), !local.hasPrefix("."), !local.hasSuffix("."), !local.contains(".."),
                plainDomain(text[text.index(after: at)...]),
                let (range, mail) = mailAddress(endingIn: text, allowingTrailing: false), range.lowerBound == 0 else { return nil }
            return (mail, true)
        }
        guard plainDomain(text.prefix { !"/?#".contains($0) }), let web = try? LinkURL("https://" + text) else { return nil }
        return (web, true)
    }

    private static func plainDomain(_ name: Substring) -> Bool {
        guard name.utf8.count <= 253, !name.hasSuffix("."), ShownHost.of(String(name))?.isDeceptive == false else { return false }
        return name.split(separator: ".").allSatisfy {
            $0.utf8.count <= 63 && !$0.hasPrefix("-") && !$0.hasSuffix("-") && !$0.lowercased().hasPrefix("xn--")
        }
    }

    /// `document` with every bare mail address in its text linked to `mailto:`, as Slack links one at send; code,
    /// links and mentions stay as they are.
    package static func linkingMailAddresses(in document: RichDocument) -> RichDocument {
        RichDocument(blocks: document.blocks.map(linkingMail(in:)))
    }

    /// `block` with its mail addresses linked.
    private static func linkingMail(in block: RichBlock) -> RichBlock {
        switch block {
        case .paragraph(let inlines): .paragraph(linkingMail(in: inlines))
        case .heading(let level, let inlines): .heading(level, linkingMail(in: inlines))
        case .quote(let blocks): .quote(blocks.map(linkingMail(in:)))
        case .list(let style, let items): .list(style, items: items.map { $0.map(linkingMail(in:)) })
        case .codeBlock, .table, .details, .rule, .maths: block
        }
    }

    /// `inlines` with the mail addresses of their text linked.
    private static func linkingMail(in inlines: [RichInline]) -> [RichInline] {
        inlines.flatMap { inline -> [RichInline] in
            switch inline {
            case .text(let text): return linkingMail(inText: text.revealForDisplay())
            case .styled(.code, _): return [inline]
            case .styled(let style, let children): return [.styled(style, linkingMail(in: children))]
            case .colored(let colors, let children): return [.colored(colors, linkingMail(in: children))]
            case .spoiler(let reason, let children): return [.spoiler(reason, linkingMail(in: children))]
            case .link, .mention, .inlineImage, .maths, .lineBreak: return [inline]
            }
        }
    }

    /// The inlines of `text`, each mail address in it a link.
    private static func linkingMail(inText text: String) -> [RichInline] {
        var out: [RichInline] = []
        var pending = ""
        var word = ""
        let flushWord = {
            if let (range, url) = mailAddress(endingIn: word, allowingTrailing: true) {
                let units = Array(word.utf16)
                pending += String(decoding: units[..<range.lowerBound], as: UTF16.self)
                if !pending.isEmpty { out.append(.text(UserText(pending))) }
                pending = ""
                out.append(.link(url, [.text(UserText(String(decoding: units[range], as: UTF16.self)))]))
                pending += String(decoding: units[range.upperBound...], as: UTF16.self)
            } else {
                pending += word
            }
            word = ""
        }
        for character in text {
            if character.isWhitespace {
                flushWord()
                pending.append(character)
            } else {
                word.append(character)
            }
        }
        flushWord()
        if !pending.isEmpty { out.append(.text(UserText(pending))) }
        return out
    }

    /// A mail address ending `word` (after an opening bracket or quote at most), or with only trailing punctuation after
    /// it when `allowingTrailing`.
    private static func mailAddress(endingIn word: String, allowingTrailing: Bool = true) -> (range: Range<Int>, url: LinkURL)? {
        let units = Array(word.utf16)
        var end = units.count
        while allowingTrailing, end > 0, isTrailingPunctuation(units[(end - 1)...]) {
            end -= 1
        }
        var start = 0
        while start < end, "<([\"'“‘".utf16.contains(units[start]) {
            start += 1
        }
        guard start < end else { return nil }
        let address = String(decoding: units[start..<end], as: UTF16.self)
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !parts[1].hasPrefix("."), !parts[1].hasSuffix("."),
            parts[0].utf16.allSatisfy(isMailLocalUnit), parts[1].utf16.allSatisfy(isMailDomainUnit),
            let url = try? LinkURL("mailto:" + address)
        else {
            return nil
        }
        return (start..<end, url)
    }

    /// Whether `units` are all punctuation that ends a sentence or a bracket, which no address takes.
    private static func isTrailingPunctuation(_ units: some Collection<UInt16>) -> Bool {
        !units.isEmpty && units.allSatisfy { ".,;:!?)]}>\"'”’".utf16.contains($0) }
    }

    /// Whether `unit` may be in an emoji's name.
    private static func isNameUnit(_ unit: UInt16) -> Bool {
        isASCIIAlphanumeric(unit) || unit == UInt16(UInt8(ascii: "_")) || unit == UInt16(UInt8(ascii: "+")) || unit == UInt16(UInt8(ascii: "-"))
    }

    /// Whether `unit` is an ASCII letter or digit.
    private static func isASCIIAlphanumeric(_ unit: UInt16) -> Bool {
        unit < 0x80 && HTMLBytes.isASCIIAlphanumeric(UInt8(unit))
    }

    /// Whether `unit` may be in a mail address's local part.
    private static func isMailLocalUnit(_ unit: UInt16) -> Bool {
        isASCIIAlphanumeric(unit) || "._%+-".utf16.contains(unit)
    }

    /// Whether `unit` may be in a mail address's domain.
    private static func isMailDomainUnit(_ unit: UInt16) -> Bool {
        isASCIIAlphanumeric(unit) || ".-".utf16.contains(unit)
    }
}
