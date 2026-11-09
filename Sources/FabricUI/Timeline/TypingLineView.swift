package import AppKit
package import FabricPresentation
internal import FabricStrings
internal import FabricSync
internal import FabricCore

/// The words of the typing line (DESIGN C59, 3.10): "Ben Ortiz is typing…", "Ava Chen and Ben Ortiz are typing…",
/// "Several people are typing…" for three or more, and nothing while nobody else types. The account's own typing is
/// never listed (`TypingModel` leaves it out).
nonisolated package enum TypingLine {
    /// The line for `members`, or nil when nobody types.
    package static func text(of members: [TypingMember]) -> String? {
        switch members.count {
        case 0: nil
        case 1: L10n.typingOne(person: name(of: members[0]))
        case 2: L10n.typingTwo(first: name(of: members[0]), second: name(of: members[1]))
        default: L10n.typingSeveral()
        }
    }

    /// The line as VoiceOver says it (C59): the words without the trailing ellipsis, "Ben Ortiz is typing"; nil when
    /// nobody types.
    package static func spoken(of members: [TypingMember]) -> String? {
        text(of: members).map { words in
            words.hasSuffix("…") ? String(words.dropLast()) : words
        }
    }

    /// The names the line spells out, in order: none for "Several people are typing…".
    package static func names(of members: [TypingMember]) -> [String] {
        members.count <= 2 ? members.map { name(of: $0).revealForDisplay() } : []
    }

    /// A member's name in the room, or their user ID while none is known.
    private static func name(of member: TypingMember) -> UserText {
        switch member.name {
        case .named(let name): name
        case .notNamed: UserText(member.user.rawValue)
        }
    }

    /// The line as the conversation composer's strip draws it ([C59]): the words of `text(of:)` in the `typingLine`
    /// role's 12 pt and `metaText`, each name in 12 pt Semibold `bodyText`; nil when nobody types.
    @MainActor
    package static func attributedText(of members: [TypingMember]) -> NSAttributedString? {
        guard let words = text(of: members) else {
            return nil
        }
        let font = FabricFont.font(.typingLine)
        let line = NSMutableAttributedString(string: words, attributes: [.font: font, .foregroundColor: FabricColor.color(.metaText)])
        let named: [NSAttributedString.Key: Any] = [
            .font: FabricFont.font(size: font.pointSize, weight: .semibold, design: .standard), .foregroundColor: FabricColor.color(.bodyText),
        ]
        let whole = words as NSString
        var taken: [NSRange] = []
        for name in names(of: members) where !name.isEmpty {
            var search = NSRange(location: 0, length: whole.length)
            while search.length > 0 {
                let found = whole.range(of: name, options: [], range: search)
                guard found.location != NSNotFound else {
                    break
                }
                guard taken.contains(where: { NSIntersectionRange($0, found).length > 0 }) else {
                    line.addAttributes(named, range: found)
                    taken.append(found)
                    break
                }
                let next = found.location + 1
                search = NSRange(location: next, length: whole.length - next)
            }
        }
        return line
    }
}

/// The typing line in the strip under the conversation card's composer (DESIGN C59): three 4 pt `metaText` dots pulsing
/// in turn over `typingCycle` (still under Reduce Motion), 6 pt, then the words of `TypingLine.attributedText`, one line,
/// tail-truncated. The composer's strip places it on its leading side and keeps the strip's height whether or not it
/// shows; it never shows under the thread card's composer, since `m.typing` names no thread.
///
/// VoiceOver reads it as one static text whose value is the spoken line ("Ben Ortiz is typing"), and a change of who is
/// typing is announced politely, as a polite live region is, only while the conversation card holds focus
/// (`hasFocus`).
///
/// ```swift
/// let line = TypingLineView()
/// line.show(typing.typing)
/// ```
package final class TypingLineView: NSView {
    /// The dots' diameter (C59).
    package static let dotDiameter: CGFloat = 4
    /// The space between the dots and the words.
    package static let dotsGap: CGFloat = 6

    /// The words drawn.
    private let words = NSTextField(labelWithString: "")
    /// The dots, rebuilt when the display options change.
    package private(set) var dots: TypingDotsView
    /// The display options the dots follow: Reduce Motion holds them still, Increase Contrast takes its colour.
    package var options = DisplayOptions.standard {
        didSet {
            guard options.motion != oldValue.motion || options.contrast != oldValue.contrast else {
                return
            }
            rebuildDots()
        }
    }
    /// Where a change is announced; none announces nothing.
    package var poster: (any AccessibilityPosting)?
    /// Whether the conversation card holds focus, when a change is announced; the composer's strip answers it (its window
    /// is key and its first responder is in the card), and a line no strip holds announces nothing.
    package var hasFocus: () -> Bool = { false }

    /// An empty line.
    package override init(frame frameRect: NSRect) {
        dots = Self.makeDots(options: .standard)
        super.init(frame: frameRect)
        words.lineBreakMode = .byTruncatingTail
        words.font = FabricFont.font(.typingLine)
        words.textColor = FabricColor.color(.metaText)
        words.setAccessibilityElement(false)
        addSubview(dots)
        addSubview(words)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        isHidden = true
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The words shown, or nil while nobody types (tests read it).
    package private(set) var text: String?
    /// The words as drawn, names in Semibold `bodyText`.
    package var attributedText: NSAttributedString {
        words.attributedStringValue
    }

    /// The width the line needs: the dots, their gap and the words; zero while nobody types.
    package private(set) var preferredWidth: CGFloat = 0

    /// Shows who of `members` is typing; a change of the spoken line is announced while the conversation has focus.
    package func show(_ members: [TypingMember]) {
        let spoken = TypingLine.spoken(of: members)
        let changed = spoken != accessibilityValue() as? String
        text = TypingLine.text(of: members)
        let drawn = TypingLine.attributedText(of: members) ?? NSAttributedString()
        words.attributedStringValue = drawn
        setAccessibilityValue(spoken)
        isHidden = text == nil
        preferredWidth = text == nil ? 0 : dots.frame.width + Self.dotsGap + ceil(drawn.size().width) + 2
        needsLayout = true
        if changed, let spoken, hasFocus() {
            poster?.announcePolitely(spoken, from: self)
        }
    }

    /// The dots at the leading side, centred on the words' line; the words after them.
    package override func layout() {
        super.layout()
        let size = dots.frame.size
        dots.frame.origin = CGPoint(x: 0, y: ((bounds.height - size.height) / 2).rounded())
        let x = size.width + Self.dotsGap
        let height = ceil(words.intrinsicContentSize.height)
        words.frame = CGRect(x: x, y: ((bounds.height - height) / 2).rounded(), width: max(bounds.width - x, 0), height: height)
    }

    /// Replaces the dots with ones that follow `options`.
    private func rebuildDots() {
        dots.removeFromSuperview()
        dots = Self.makeDots(options: options)
        addSubview(dots)
        needsLayout = true
    }

    /// The line's dots under `options`.
    private static func makeDots(options: DisplayOptions) -> TypingDotsView {
        TypingDotsView(role: .fixed(.metaText), motion: options.motion, contrast: options.contrast, diameter: dotDiameter)
    }
}
