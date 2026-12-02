package import FabricComponents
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

    /// Fits whole graphemes around an ellipsis, preserving the end of similar names.
    static func compactText(of members: [TypingMember], fits: (String) -> Bool) -> String? {
        guard (1...2).contains(members.count) else { return text(of: members) }
        let names = names(of: members)
        func sentence(_ limit: Int) -> String {
            let fitted = names.map { name -> UserText in
                guard name.count > limit else { return UserText(name) }
                let tail = limit / 3
                return UserText(String(name.prefix(limit - tail)) + "…" + String(name.suffix(tail)))
            }
            return fitted.count == 1 ? L10n.typingOne(person: fitted[0]) : L10n.typingTwo(first: fitted[0], second: fitted[1])
        }
        var low = 0
        var high = names.map(\.count).max() ?? 0
        while low < high {
            let mid = (low + high + 1) / 2
            if fits(sentence(mid)) { low = mid } else { high = mid - 1 }
        }
        return sentence(low)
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

/// Adapts the room's typing membership and display options to the typing indicator.
package final class TypingLineView: TypingStatusLineView {
    /// The dots follow the room's motion and contrast settings.
    package var options = DisplayOptions.standard {
        didSet {
            guard options.motion != oldValue.motion || options.contrast != oldValue.contrast else { return }
            dots = Self.makeDots(options: options)
            replaceDots(dots)
        }
    }

    /// The mark used to indicate typing.
    package private(set) var dots: TypingDotsView

    /// Creates an inactive typing line.
    package init(frame: NSRect = .zero) {
        dots = Self.makeDots(options: .standard)
        super.init(frame: frame, indicator: dots, font: FabricFont.font(.typingLine), ink: FabricColor.color(.metaText))
    }

    /// Typing lines are built in code.
    package required init?(coder: NSCoder) { nil }

    /// Formats the full line for display and VoiceOver, with a collective fallback for narrow slots.
    package func show(_ members: [TypingMember]) {
        show(named: TypingLine.attributedText(of: members), compact: nil, spoken: TypingLine.spoken(of: members)) { fits in
            TypingLine.compactText(of: members, fits: fits)
        }
    }

    /// The C59 dots under the current motion and contrast settings.
    private static func makeDots(options: DisplayOptions) -> TypingDotsView {
        TypingDotsView(role: .fixed(.metaText), motion: options.motion, contrast: options.contrast, diameter: TranscriptOverlayMetrics.typingDot)
    }
}
