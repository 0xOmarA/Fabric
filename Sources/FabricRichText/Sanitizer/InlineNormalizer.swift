internal import FabricCore

/// HTML whitespace rules for the inline content of one paragraph, heading, summary or caption, followed by link
/// detection (ES 1.7.3, RENDER-12).
///
/// Outside `pre`, runs of ASCII whitespace collapse to one space across element boundaries, spaces at the
/// start and end of a line disappear, a final `br` adds no empty line, empty wrappers are removed, adjacent
/// text merges, and text outside links, mentions, inline code and maths is scanned for links and mentions.
/// The result is canonical: normalising it again changes nothing, which is what makes the HTML round trip of
/// `HTMLSerializer` the identity. A link keeps the target it was built with: whitespace rules only change
/// whitespace, never whether a link's trimmed visible text is itself a URL, so its disclosure stays right.
enum InlineNormalizer {
    /// The normalised form of `inlines`.
    static func normalize(_ inlines: [RichInline]) -> [RichInline] {
        var leading = WhitespaceState.lineStart
        let collapsed = collapse(inlines, state: &leading)
        var trailing = WhitespaceState.lineStart
        let trimmed = dropFinalLineBreak(trimTrailing(collapsed, state: &trailing))
        return autolink(merge(pruned(trimmed)), scan: .enabled)
    }

    /// `inlines` with links and mentions detected in text outside links, mentions, inline code and maths, and
    /// nothing else changed.
    static func linkified(_ inlines: [RichInline]) -> [RichInline] {
        autolink(merge(inlines), scan: .enabled)
    }

    /// `inlines` with every link and mention replaced by its content.
    static func unlinked(_ inlines: [RichInline]) -> [RichInline] {
        merge(
            inlines.flatMap { inline -> [RichInline] in
                switch inline {
                case .link(_, let children), .mention(_, let children, _): unlinked(children)
                case .styled(let style, let children): [.styled(style, unlinked(children))]
                case .colored(let colors, let children): [.colored(colors, unlinked(children))]
                case .spoiler(let reason, let children): [.spoiler(reason, unlinked(children))]
                case .maths(let source, let fallback): [.maths(source: source, fallback: unlinked(fallback))]
                case .text, .inlineImage, .lineBreak: [inline]
                }
            })
    }

    /// Whether the content before the current position ended a line or with a space, so a following space
    /// is dropped; going backwards, whether the content after the position starts a line.
    private enum WhitespaceState {
        /// At a line boundary or after a space.
        case lineStart
        /// After visible content.
        case content
    }

    /// Whether text at a position is scanned for links.
    private enum Scanning {
        /// Outside links, mentions, inline code and maths.
        case enabled
        /// Inside one of them.
        case disabled
    }

    /// Collapses whitespace runs and drops spaces that follow a space or a line start.
    private static func collapse(_ inlines: [RichInline], state: inout WhitespaceState) -> [RichInline] {
        inlines.map { inline in
            switch inline {
            case .text(let text):
                let collapsed = collapsedWhitespace(text.revealForDisplay(), after: state)
                if let last = collapsed.utf8.last {
                    state = last == UInt8(ascii: " ") ? .lineStart : .content
                }
                return .text(UserText(collapsed))
            case .lineBreak:
                state = .lineStart
                return inline
            case .inlineImage, .maths:
                state = .content
                return inline
            case .mention(let target, let children, let action):
                let result = RichInline.mention(target, collapse(children, state: &state), action: action)
                state = .content
                return result
            case .styled(let style, let children):
                return .styled(style, collapse(children, state: &state))
            case .link(let target, let children):
                return .link(target, collapse(children, state: &state))
            case .colored(let colors, let children):
                return .colored(colors, collapse(children, state: &state))
            case .spoiler(let reason, let children):
                return .spoiler(reason, collapse(children, state: &state))
            }
        }
    }

    /// `text` with every run of ASCII whitespace as one space, without a leading space after `state`'s space or
    /// line start.
    private static func collapsedWhitespace(_ text: String, after state: WhitespaceState) -> String {
        var output: [UInt8] = []
        output.reserveCapacity(text.utf8.count)
        var previousIsSpace = state == .lineStart
        for byte in text.utf8 {
            if HTMLBytes.isWhitespace(byte) {
                if !previousIsSpace {
                    output.append(UInt8(ascii: " "))
                    previousIsSpace = true
                }
            } else {
                output.append(byte)
                previousIsSpace = false
            }
        }
        return output.count == text.utf8.count && output.elementsEqual(text.utf8) ? text : String(decoding: output, as: UTF8.self)
    }

    /// Removes the space at the end of each line, walking backwards.
    private static func trimTrailing(_ inlines: [RichInline], state: inout WhitespaceState) -> [RichInline] {
        inlines.reversed().map { inline -> RichInline in
            switch inline {
            case .text(let text):
                guard state == .lineStart else {
                    return inline
                }
                let value = text.revealForDisplay()
                let trimmed = value.utf8.last == UInt8(ascii: " ") ? String(value.dropLast()) : value
                if !trimmed.isEmpty {
                    state = .content
                }
                return .text(UserText(trimmed))
            case .lineBreak:
                state = .lineStart
                return inline
            case .inlineImage, .maths:
                state = .content
                return inline
            case .mention(let target, let children, let action):
                let result = RichInline.mention(target, trimTrailing(children, state: &state), action: action)
                state = .content
                return result
            case .styled(let style, let children):
                return .styled(style, trimTrailing(children, state: &state))
            case .link(let target, let children):
                return .link(target, trimTrailing(children, state: &state))
            case .colored(let colors, let children):
                return .colored(colors, trimTrailing(children, state: &state))
            case .spoiler(let reason, let children):
                return .spoiler(reason, trimTrailing(children, state: &state))
            }
        }.reversed()
    }

    /// `inlines` without the line breaks that end them, however deeply nested, so trailing `br`s add no line. Outgoing
    /// text applies the same rule before it writes HTML (`OutgoingText`), so what it sends reads back unchanged.
    static func dropFinalLineBreak(_ inlines: [RichInline]) -> [RichInline] {
        droppingTrailingBreaks(inlines).inlines
    }

    /// The end of a list of inlines after trailing line breaks were removed.
    private struct TrailingTrim {
        /// What is left.
        let inlines: [RichInline]
        /// Whether visible content now ends the list.
        let ending: TrailingEnding
    }

    /// What ends a list after trimming.
    private enum TrailingEnding {
        /// Visible content.
        case content
        /// Nothing: the list held only line breaks, empty text and empty wrappers.
        case exhausted
    }

    /// Removes trailing line breaks, empty text and wrappers that held only those, from the end backwards.
    private static func droppingTrailingBreaks(_ inlines: [RichInline]) -> TrailingTrim {
        var kept = inlines
        while let last = kept.last {
            let inner: TrailingTrim
            let rebuild: ([RichInline]) -> RichInline
            switch last {
            case .lineBreak:
                kept.removeLast()
                continue
            case .text(let text):
                guard text.revealForDisplay().isEmpty else {
                    return TrailingTrim(inlines: kept, ending: .content)
                }
                kept.removeLast()
                continue
            case .mention, .inlineImage, .maths:
                return TrailingTrim(inlines: kept, ending: .content)
            case .styled(let style, let children):
                inner = droppingTrailingBreaks(children)
                rebuild = { .styled(style, $0) }
            case .link(let target, let children):
                inner = droppingTrailingBreaks(children)
                rebuild = { .link(target, $0) }
            case .colored(let colors, let children):
                inner = droppingTrailingBreaks(children)
                rebuild = { .colored(colors, $0) }
            case .spoiler(let reason, let children):
                inner = droppingTrailingBreaks(children)
                rebuild = { .spoiler(reason, $0) }
            }
            kept.removeLast()
            switch inner.ending {
            case .content:
                kept.append(rebuild(inner.inlines))
                return TrailingTrim(inlines: kept, ending: .content)
            case .exhausted:
                continue
            }
        }
        return TrailingTrim(inlines: kept, ending: .exhausted)
    }

    /// `inlines` without empty text and without wrappers left empty; mentions, images, maths and line breaks
    /// are kept even when empty, because they show something of their own.
    private static func pruned(_ inlines: [RichInline]) -> [RichInline] {
        inlines.compactMap { inline -> RichInline? in
            switch inline {
            case .text(let text):
                return text.revealForDisplay().isEmpty ? nil : inline
            case .styled(let style, let children):
                let kept = pruned(children)
                return kept.isEmpty ? nil : .styled(style, kept)
            case .link(let target, let children):
                let kept = pruned(children)
                return kept.isEmpty ? nil : .link(target, kept)
            case .colored(let colors, let children):
                let kept = pruned(children)
                return kept.isEmpty ? nil : .colored(colors, kept)
            case .spoiler(let reason, let children):
                let kept = pruned(children)
                return kept.isEmpty ? nil : .spoiler(reason, kept)
            case .mention(let target, let children, let action):
                return .mention(target, pruned(children), action: action)
            case .inlineImage, .maths, .lineBreak:
                return inline
            }
        }
    }

    /// `inlines` with adjacent text merged at every level.
    private static func merge(_ inlines: [RichInline]) -> [RichInline] {
        inlines.reduce(into: [RichInline]()) { result, inline in
            let merged: RichInline =
                switch inline {
                case .styled(let style, let children): .styled(style, merge(children))
                case .link(let target, let children): .link(target, merge(children))
                case .colored(let colors, let children): .colored(colors, merge(children))
                case .spoiler(let reason, let children): .spoiler(reason, merge(children))
                case .mention(let target, let children, let action): .mention(target, merge(children), action: action)
                case .text, .inlineImage, .maths, .lineBreak: inline
                }
            if case .text(let text) = merged, case .text(let previous) = result.last {
                result[result.count - 1] = .text(UserText(previous.revealForDisplay() + text.revealForDisplay()))
            } else {
                result.append(merged)
            }
        }
    }

    /// `inlines` with text outside links, mentions, inline code and maths split into text, links and mentions.
    private static func autolink(_ inlines: [RichInline], scan: Scanning) -> [RichInline] {
        inlines.flatMap { inline -> [RichInline] in
            switch inline {
            case .text(let text):
                switch scan {
                case .enabled: LinkScanner.inlines(in: text.revealForDisplay())
                case .disabled: [inline]
                }
            case .styled(.code, let children): [.styled(.code, autolink(children, scan: .disabled))]
            case .styled(let style, let children): [.styled(style, autolink(children, scan: scan))]
            case .colored(let colors, let children): [.colored(colors, autolink(children, scan: scan))]
            case .spoiler(let reason, let children): [.spoiler(reason, autolink(children, scan: scan))]
            case .link, .mention, .inlineImage, .maths, .lineBreak: [inline]
            }
        }
    }
}
