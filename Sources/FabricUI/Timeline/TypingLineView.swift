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

    /// A member's name in the room, or their user ID while none is known.
    private static func name(of member: TypingMember) -> UserText {
        switch member.name {
        case .named(let name): name
        case .notNamed: UserText(member.user.rawValue)
        }
    }

    /// The line as the conversation composer's strip draws it ([C59], `ComposerSurfaceView.showTyping`): the words of
    /// `text(of:)` in the `typingLine` role's 12 pt and `metaText`, or nil when nobody types.
    @MainActor
    package static func attributedText(of members: [TypingMember]) -> NSAttributedString? {
        text(of: members).map { words in
            NSAttributedString(string: words, attributes: [.font: FabricFont.font(.typingLine), .foregroundColor: FabricColor.color(.metaText)])
        }
    }
}

/// The typing line in the strip under the conversation card's composer (DESIGN C59): 12 pt `metaText` at the strip's
/// leading side, one line, tail-truncated. The composer's strip places it; it never shows under the thread card's
/// composer, since `m.typing` names no thread.
///
/// ```swift
/// let line = TypingLineView()
/// line.show(typing.typing)
/// ```
package final class TypingLineView: NSView {
    /// The words drawn.
    private let words = RowTextView()

    /// An empty line.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(words)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Lines are placed from the top.
    package override var isFlipped: Bool {
        true
    }

    /// The words shown, or nil while nobody types (tests read it).
    package private(set) var text: String?

    /// Shows who of `members` is typing.
    package func show(_ members: [TypingMember]) {
        text = TypingLine.text(of: members)
        setAccessibilityValue(text)
        isHidden = text == nil
        needsLayout = true
    }

    /// Frames the words in the line.
    package override func layout() {
        super.layout()
        words.frame = bounds
        words.show(text.map { [RowLine(text: $0, frame: NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height), style: .status)] } ?? [])
    }
}
