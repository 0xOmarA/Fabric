internal import FabricCore
internal import FabricProtocol
internal import FabricRichText

/// Inline content: styles become attributes, links, pills, spoilers and decorations become spans.
extension DocumentWriter {
    /// The object replacement character an inline image occupies in the text.
    static let objectReplacement = "\u{FFFC}"

    /// What remains of one level of formatting. Keep the stack here instead of recursing for every
    /// style in a message. Text measurement also runs on workers with small stacks.
    private struct InlineLevel {
        /// Siblings still to emit when processing returns from a child.
        var remaining: ArraySlice<RichInline>
        /// Style inherited by this level’s children.
        let attributes: TextAttributes
        /// Optional span to close after the last child has been written.
        let span: SpanKind?
        /// Output position at which the enclosing span began.
        let start: Int
        /// Whether the original mention words need the resolved mention pill after them.
        let followsWithPill: Bool

        /// Starts a level with a slice so nested formatting can be traversed without recursive calls.
        init(_ content: [RichInline], _ attributes: TextAttributes, span: SpanKind? = nil, from start: Int = 0, followsWithPill: Bool = false) {
            remaining = content[...]
            self.attributes = attributes
            self.span = span
            self.start = start
            self.followsWithPill = followsWithPill
        }
    }

    /// Writes inlines with `attributes` as the inherited style, closing spans from the inside out.
    mutating func inlines(_ content: [RichInline], _ attributes: TextAttributes) {
        var level = InlineLevel(content, attributes)
        var parents = [InlineLevel]()
        while true {
            if let next = level.remaining.popFirst() {
                if let children = inline(next, level.attributes) {
                    parents.append(level)
                    level = children
                }
                continue
            }
            if let span = level.span {
                output.addSpan(span, from: level.start)
            }
            guard let parent = parents.popLast() else { return }
            if level.followsWithPill, case .mentionWords(let target, let action) = level.span {
                output.append(" ", parent.attributes)
                pill(target, action, parent.attributes)
            }
            level = parent
        }
    }

    /// Writes a leaf or returns the children to visit before the next sibling.
    private mutating func inline(_ inline: RichInline, _ attributes: TextAttributes) -> InlineLevel? {
        switch inline {
        case .text(let text):
            words(text.revealForDisplay(), attributes)
        case .styled(let style, let children):
            return styled(style, children, attributes)
        case .link(let target, let children):
            return InlineLevel(children, attributes.colored(.link).underlined(), span: .link(target), from: output.markStart())
        case .mention(let target, let children, let action):
            if case .room(.id, _) = target, case .unknown = names.name(for: target), MentionShape.words(of: children).contains(where: { !$0.isWhitespace }) {
                // A room by ID whose name this Mac does not know yet reads as the link's own words, never its ID and
                // never as a pill; the pill shows once the name is known. An alias pill shows the alias.
                return InlineLevel(children, attributes.colored(.link), span: .mentionWords(target, action: action), from: output.markStart())
            }
            if MentionShape.of(target, words: MentionShape.words(of: children)) == .wordsAndPill {
                // Words the sender wrote over a link to a message stay theirs, as ordinary link text that opens the
                // message, and the message's pill follows them (owner's decision, 2026-11-18): the pill, which never
                // shows the sender's text, says where the link really goes.
                return InlineLevel(
                    children, attributes.colored(.link), span: .mentionWords(target, action: action),
                    from: output.markStart(), followsWithPill: true)
            }
            pill(target, action, attributes)
        case .colored(let colors, let children):
            let foreground = colors.foregroundColor.map { attributes.colored(.declared($0)) } ?? attributes
            return InlineLevel(children, foreground, span: colors.backgroundColor.map(SpanKind.highlight), from: output.markStart())
        case .spoiler(_, let children):
            let id = SpoilerID(ordinal: spoilerCount)
            spoilerCount += 1
            return InlineLevel(children, attributes, span: .spoiler(id), from: output.markStart())
        case .inlineImage(let source, let alt, let kind):
            let start = output.markStart()
            let reserved = imageSize(kind, font: attributes.font)
            output.append(Self.objectReplacement, attributes.reserving(reserved))
            output.addSpan(.inlineImage(InlineImage(source: source, alt: alt, kind: kind), size: reserved), from: start)
        case .maths(let source, let fallback):
            return maths(source: source, fallback: fallback, attributes)
        case .lineBreak:
            output.append("\u{2028}", attributes)
        }
        return nil
    }

    /// Emits the visible mention and its action together, using separate styling for room notifications.
    private mutating func pill(_ target: MentionTarget, _ action: MatrixURIAction?, _ attributes: TextAttributes) {
        // Slack's pills (`rich-content/002`, `messages/024`): a person, a room or a message in the mention ink; `@room`,
        // as Slack's @here and @channel, bold in the text's own ink on its yellow pill.
        let start = output.markStart()
        let pill = target == .roomNotification
            ? attributes.weight(.bold).colored(attributes.color == .context ? .roomMention : attributes.color)
            : attributes.colored(.mention)
        output.append(pillText(target), pill)
        output.addSpan(.mention(target, action: action), from: start)
    }

    /// Writes words, each emoji among them in the emoji face at Slack's inline emoji size, lowered to the line's middle and
    /// kerned to Slack's spacing, so it never makes its line taller.
    private mutating func words(_ text: String, _ attributes: TextAttributes) {
        guard attributes.font.family == .text, text.unicodeScalars.contains(where: { $0.value > 0xFF && $0.properties.isEmoji }) else {
            output.append(text, attributes)
            return
        }
        let scale = attributes.font.size / metrics.base
        let shift: Double = if case .offset(let points) = attributes.baseline { points } else { 0 }
        let emoji = TextAttributes(
            font: FontKey(family: .emoji, weight: .regular, slant: .upright, size: metrics.inlineEmojiSize * scale), color: attributes.color,
            underline: attributes.underline, baseline: .offset(shift - metrics.inlineEmojiDrop * scale), content: .glyphs,
            emojiAdvance: metrics.inlineEmojiAdvance * scale)
        var run = ""
        var runIsEmoji = false
        for character in text {
            let isEmoji = EmojiClassifier.isEmoji(character)
            if isEmoji != runIsEmoji, !run.isEmpty {
                output.append(run, runIsEmoji ? emoji : attributes)
                run = ""
            }
            runIsEmoji = isEmoji
            run.append(character)
        }
        output.append(run, runIsEmoji ? emoji : attributes)
    }

    /// Writes an inline formula (`span data-mx-maths`, W12.6): typeset in text style in the size and colour of the text
    /// around it, as one object character the formula's box is drawn over; or, when the typesetter cannot set its source,
    /// the sender's fallback in the surrounding style, or the source in monospace when the fallback shows nothing
    /// (`MathsDisplay`). Either way a span keeps the source.
    private mutating func maths(source: UserText, fallback: [RichInline], _ attributes: TextAttributes) -> InlineLevel? {
        let start = output.markStart()
        output.hasWidthDependentFormula = true
        let presentation: MathsSpanPresentation
        do {
            let formula = try MathsFormula.typeset(
                source.revealForDisplay(), mode: .inline, size: attributes.font.size, color: attributes.color, metrics: metrics,
                availableWidth: textWidth)
            output.append(Self.objectReplacement, attributes.reservingFormula(formula.extent))
            presentation = .typeset(formula)
        } catch {
            switch MathsDisplay.of(source: source, fallback: fallback) {
            case .fallback(let shown):
                return InlineLevel(shown, attributes, span: .maths(MathsSpan(source: source, presentation: .fallback)), from: start)
            case .source(let shown):
                presentation = .source
                output.append(shown.revealForDisplay(), attributes.family(.monospace))
            }
        }
        output.addSpan(.maths(MathsSpan(source: source, presentation: presentation)), from: start)
        return nil
    }

    /// Writes styled children: bold and italic change the font, underline is drawn by Core Text, superscript and
    /// subscript shrink and shift, strikethrough and inline code are decorations the view draws.
    private mutating func styled(_ style: InlineStyle, _ children: [RichInline], _ attributes: TextAttributes) -> InlineLevel {
        switch style {
        case .bold:
            // Bold inside a black heading keeps the heading's weight.
            InlineLevel(children, attributes.font.weight == .black ? attributes : attributes.weight(.bold))
        case .italic:
            InlineLevel(children, attributes.slant(.italic))
        case .underline:
            InlineLevel(children, attributes.underlined())
        case .superscript:
            InlineLevel(children, attributes.shifted(scale: metrics.scriptScale, by: metrics.superscriptOffset, within: metrics))
        case .subscript:
            InlineLevel(children, attributes.shifted(scale: metrics.scriptScale, by: metrics.subscriptOffset, within: metrics))
        case .strikethrough:
            InlineLevel(children, attributes, span: .strikethrough, from: output.markStart())
        case .code:
            InlineLevel(children, attributes.inlineCode(using: metrics), span: .inlineCode, from: output.markStart())
        }
    }

    /// The text a pill shows: the name this Mac knows for its person or room (`names`; for a message, "Message in" and its
    /// conversation, which the window's names say), else the identifier itself (a room ID not known yet is written as the
    /// link's words instead, not as a pill, `inline`), never the text the sender wrapped the link in, which anyone can make read "#announcements" or "@Alice (IT)"
    /// (ES 1.7.4; the hostile-input audit's A7). A person's pill reads "@" before the name and a room's "#".
    private func pillText(_ target: MentionTarget) -> String {
        if case .known(let name) = names.name(for: target), !name.revealForDisplay().isEmpty {
            return Self.mark(name.revealForDisplay(), for: target)
        }
        return switch target {
        case .user(let user): user.rawValue
        case .room(let room, _), .event(let room, _, _): room.rawValue
        case .roomNotification: MentionTarget.roomNotificationText
        }
    }

    /// `text` with "@" before it on a person's pill and "#" on a room's, as Slack's mentions read, unless it has one.
    private static func mark(_ text: String, for target: MentionTarget) -> String {
        switch target {
        case .user where !text.hasPrefix("@"): "@" + text
        case .room where !text.hasPrefix("#"): "#" + text
        case .user, .room, .event, .roomNotification: text
        }
    }

    /// The space a custom emoji reserves: its declared size scaled down to at most two line heights tall
    /// (ES 1.7.2), or one line height square when the size is absent or unusable.
    private func imageSize(_ kind: InlineImageKind, font: FontKey) -> LayoutSize {
        let line = metrics.inlineObjectLineHeight
        switch kind {
        case .customEmote where font.family == .emoji:
            return LayoutSize(width: font.size, height: font.size)
        case .picture(.valid(let pixels)):
            let height = min(Double(pixels.height), 2 * line)
            let width = height * Double(pixels.width) / Double(pixels.height)
            return LayoutSize(width: min(max(width, 1), 8 * line), height: max(height, 1))
        case .picture(.invalid), .picture(.absent), .customEmote:
            return LayoutSize(width: line, height: line)
        }
    }
}

/// Derived attributes for nested inline styles.
extension TextAttributes {
    /// Styles inline code at the transcript's size, retaining heading and script scaling.
    func inlineCode(using metrics: StyleMetrics) -> TextAttributes {
        /// The point size after applying the inline code role once.
        let size = font.family == .monospace ? font.size : metrics.sheet.inlineCodePointSize * (font.size / metrics.base)
        /// The inline code ink, or the inherited ink for a sheet without this role.
        let ink = metrics.sheet.inks.inlineCode.map(TextColor.inlineCode) ?? color
        return with(font: FontKey(family: .monospace, weight: font.weight, slant: font.slant, size: size)).colored(ink)
    }

    /// The same attributes in `color`.
    func colored(_ color: TextColor) -> TextAttributes {
        TextAttributes(font: font, color: color, underline: underline, baseline: baseline, content: content)
    }

    /// The same attributes with weight `weight`.
    func weight(_ weight: FontWeight) -> TextAttributes {
        with(font: FontKey(family: font.family, weight: weight, slant: font.slant, size: font.size))
    }

    /// The same attributes with slant `slant`.
    func slant(_ slant: FontSlant) -> TextAttributes {
        with(font: FontKey(family: font.family, weight: font.weight, slant: slant, size: font.size))
    }

    /// The same attributes in the `family` typeface.
    func family(_ family: FontFamily) -> TextAttributes {
        with(font: FontKey(family: family, weight: font.weight, slant: font.slant, size: font.size))
    }

    /// The same attributes, underlined.
    func underlined() -> TextAttributes {
        TextAttributes(font: font, color: color, underline: .single, baseline: baseline, content: content)
    }

    /// The same attributes at `scale` times the size, shifted by `offset` points from the current baseline.
    ///
    /// Nested scripts compound, so the size stops at `metrics.minimumScriptSize` and the total shift at
    /// `metrics.maximumScriptShift` either way: a hundred nested `sup` elements stay a legible, bounded line.
    func shifted(scale: Double, by offset: Double, within metrics: StyleMetrics) -> TextAttributes {
        let current: Double =
            switch baseline {
            case .none: 0
            case .offset(let points): points
            }
        let limit = metrics.maximumScriptShift
        return TextAttributes(
            font: FontKey(
                family: font.family, weight: font.weight, slant: font.slant,
                size: max(font.size * scale, metrics.minimumScriptSize)),
            color: color, underline: underline, baseline: .offset(min(max(current + offset, -limit), limit)), content: content)
    }

    /// The same attributes reserving `size` for an inline object.
    func reserving(_ size: LayoutSize) -> TextAttributes {
        TextAttributes(font: font, color: color, underline: underline, baseline: baseline, content: .object(size))
    }

    /// The attributes of a formula's object character: `extent` reserved on the baseline, neither underlined nor
    /// shifted, so the formula's box is where its drawing goes.
    func reservingFormula(_ extent: FormulaExtent) -> TextAttributes {
        TextAttributes(font: font, color: color, underline: .none, baseline: .none, content: .formula(extent))
    }

    /// The same attributes in `font`.
    private func with(font: FontKey) -> TextAttributes {
        TextAttributes(font: font, color: color, underline: underline, baseline: baseline, content: content)
    }
}
