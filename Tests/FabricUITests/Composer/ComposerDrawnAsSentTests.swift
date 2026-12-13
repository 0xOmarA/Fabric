import AppKit
import FabricComponents
import FabricCore
import FabricRichText
import FabricUI
import Testing

/// The owner's first report of 2026-11-18: nothing in the box was drawn as it would be sent (a numbered list showed no
/// numbers). Each format the bar offers is typed or keyed into a box in a window of the test's own, and the test reads
/// what is drawn (the marks laid over the text, the pixels of a render, the text's own attributes) and what would be
/// sent (`body` and `formatted_body` from the send path's builder), which must be one structure.
@MainActor
@Suite
struct ComposerDrawnAsSentTests {
    /// A numbered list draws its numbers, 1, 2, 3, in the indent before each item, where the pixels hold ink and a plain
    /// line's indent holds none; it is sent as an ordered list of the same three items.
    @Test func numberedListDrawsItsNumbersAndIsSentAsOne() throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type("1. one\ntwo\nthree")
        let markers = keyboard.markers
        let marks = keyboard.marks
        let grid = try keyboard.pixels()
        let sent = keyboard.sent

        // Assert
        #expect(markers == ["1.", "2.", "3."])
        #expect(marks.count == 3)
        for mark in marks {
            #expect(ComposerKeyboard.inked(grid, in: mark.rect.insetBy(dx: 0, dy: 2)) > 10, "no number drawn at \(mark.rect)")
        }
        #expect(sent.html == "<ol><li>one</li><li>two</li><li>three</li></ol>")
        #expect(sent.body == "1. one\n2. two\n3. three")
    }

    /// Items come and go and the numbers follow: the middle item deleted, the last is numbered 2, and the list sent has
    /// two items.
    @Test func numbersFollowItemsThatComeAndGo() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("1. one\ntwo\nthree")
        let before = keyboard.markers

        // Act
        keyboard.select(NSRange(location: 4, length: 4))
        keyboard.press(.backspace)
        let after = keyboard.markers

        // Assert
        #expect(before == ["1.", "2.", "3."])
        #expect(keyboard.view.string == "one\nthree")
        #expect(after == ["1.", "2."])
        #expect(keyboard.sent.html == "<ol><li>one</li><li>three</li></ol>")
    }

    /// A bulleted list draws a bullet before each item and is sent as an unordered list.
    @Test func bulletedListDrawsItsBullets() throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type("- apples\npears")
        let grid = try keyboard.pixels()

        // Assert
        #expect(keyboard.markers == ["\u{2022}", "\u{2022}"])
        for mark in keyboard.marks {
            #expect(ComposerKeyboard.inked(grid, in: mark.rect) > 4)
        }
        #expect(keyboard.sent.html == "<ul><li>apples</li><li>pears</li></ul>")
        #expect(keyboard.sent.body == "- apples\n- pears")
    }

    /// Wrapped quote lines share one continuous bar while typing, deleting and moving to a plain paragraph.
    @Test func aTypedQuoteTracksItsWrappedLinesInBothDirections() throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.frame.size.width = 240
        keyboard.type("An ordinary first line\n>quoted")
        let original = try #require(keyboard.marks.first { $0.kind == .quoteBar })
        let continuation = " words to wrap followed by " + String(repeating: "lengthy", count: 12)
        var frames: [CGRect] = []
        var keptCaret = true

        // Act
        for character in continuation {
            keyboard.type(String(character))
            let bar = try #require(keyboard.marks.first { $0.kind == .quoteBar }).rect
            let caret = try #require(keyboard.view.caretRect())
            frames.append(bar)
            keptCaret = keptCaret && bar.minY <= caret.midY && bar.maxY >= caret.midY
        }
        keyboard.backspace(continuation.count)
        let restored = keyboard.marks
        keyboard.type("\n")
        keyboard.press(.backspace)
        keyboard.type("Now writing a plain paragraph.")
        let plain = try #require(keyboard.view.caretRect())
        let final = try #require(keyboard.marks.first { $0.kind == .quoteBar })

        // Assert
        #expect(frames.allSatisfy { $0.minY == original.rect.minY })
        let wrapped = try #require(frames.last)
        #expect(wrapped.height > original.rect.height * 2)
        #expect(keptCaret && restored == [original])
        #expect(final.rect.maxY <= plain.minY + 1)
    }

    /// A quote draws its bar beside its lines in the composer's quote bar colour; it is sent as a block quote.
    @Test func quoteDrawsItsBar() throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type(">a wise word\nsaid twice")
        let bars = keyboard.marks.filter { $0.kind == .quoteBar }
        let grid = try keyboard.pixels()
        let bar = try #require(bars.first)

        // Assert
        #expect(bars.count == 1)
        #expect(ComposerKeyboard.looks(grid.colour(atPoint: CGPoint(x: bar.rect.midX, y: bar.rect.midY)), like: .composerQuoteBar), "\(grid.colour(atPoint: CGPoint(x: bar.rect.midX, y: bar.rect.midY))) at \(bar.rect)")
        var lines = (top: CGFloat.greatestFiniteMagnitude, bottom: CGFloat(0))
        let layout = try #require(keyboard.view.textLayoutManager)
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            lines = (min(lines.top, fragment.layoutFragmentFrame.minY), max(lines.bottom, fragment.layoutFragmentFrame.maxY))
            return true
        }
        let origin = keyboard.view.textContainerOrigin.y
        #expect(bar.rect.minY <= origin + lines.top + 1 && bar.rect.maxY >= origin + lines.bottom, "\(bar.rect)")
        #expect(keyboard.document == RichDocument(blocks: [.quote([.paragraph([.text("a wise word"), .lineBreak, .text("said twice")])])]))
        #expect(keyboard.sent.html?.hasPrefix("<blockquote>") == true && keyboard.sent.html?.hasSuffix("</blockquote>") == true)
        #expect(keyboard.sent.body == "> a wise word\n> said twice")
    }

    /// Inline code draws its chip behind its run in the monospaced font and the inline code ink, and is sent as code.
    @Test func inlineCodeDrawsItsChipAndMonospace() throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type("run `make` now")
        let chips = keyboard.marks.filter { $0.kind == .inlineCode }
        let grid = try keyboard.pixels()
        let chip = try #require(chips.first)
        let storage = try #require(keyboard.view.storage)
        let font = try #require(storage.fontAttributes(in: NSRange(location: 5, length: 1))[.font] as? NSFont)

        // Assert
        #expect(chips.count == 1)
        #expect(ComposerKeyboard.looks(grid.colour(atPoint: CGPoint(x: chip.rect.minX + 1.5, y: chip.rect.midY)), like: .inlineCodeFill), "\(grid.colour(atPoint: CGPoint(x: chip.rect.minX + 1.5, y: chip.rect.midY))) at \(chip.rect)")
        #expect(font.isFixedPitch)
        #expect(keyboard.sent.html == "run <code>make</code> now")
    }

    /// A chip between words uses real layout space: its edges meet its neighbours, as in the sent message, and the caret
    /// at either edge stands inside the chip, halfway between its edge and its code. Its start and end remain editable at
    /// the original offsets.
    @Test func inlineCodeReservesSpaceBetweenNeighbours() throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type("XmakeX")
        keyboard.select(NSRange(location: 1, length: 4))
        #expect(keyboard.shortcut(for: .inlineCode))
        let chip = try #require(keyboard.marks.first { $0.kind == .inlineCode })
        let storage = try #require(keyboard.view.storage)
        let plain = try #require(storage.fontAttributes(in: NSRange(location: 0, length: 1))[.font] as? NSFont)
        let code = try #require(storage.fontAttributes(in: NSRange(location: 1, length: 1))[.font] as? NSFont)
        let wordWidth = ("make" as NSString).size(withAttributes: [.font: code]).width
        let neighbourWidth = ("X" as NSString).size(withAttributes: [.font: plain]).width

        keyboard.select(NSRange(location: 0, length: 0))
        let left = try #require(keyboard.view.caretRect()).minX
        keyboard.press(.right)
        let start = try #require(keyboard.view.caretRect()).minX
        for _ in 0..<4 { keyboard.press(.right) }
        let right = try #require(keyboard.view.caretRect()).minX

        // Assert
        #expect(abs(chip.rect.width - wordWidth - 8) < 0.5)
        #expect(abs(chip.rect.minX - (left + neighbourWidth)) < 0.5)
        #expect(abs(start - chip.rect.minX - 2) < 0.5)
        #expect(abs(chip.rect.maxX - right - 2) < 0.5)
        #expect(keyboard.view.selectedRange() == NSRange(location: 5, length: 0))
        #expect(keyboard.view.string == "XmakeX")
        #expect(keyboard.sent.html == "X<code>make</code>X")
    }

    /// A code span can start and finish at the field's edges, including when a long word is broken across lines: the
    /// first line starts one chip side in, and where the wrap cuts the chip it is drawn flush with the text column.
    @Test func inlineCodeReservesSpaceOnEachWrappedLine() throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        let word = "abcdefghijklmnopqrstuvwxyz"

        // Act
        keyboard.type(word)
        keyboard.select(NSRange(location: 0, length: word.count))
        #expect(keyboard.shortcut(for: .inlineCode))
        let width = 89.0
        let height = keyboard.view.laidOutHeight(width: width)
        let chips = keyboard.marks.filter { $0.kind == .inlineCode }.sorted { $0.rect.minY < $1.rect.minY }
        keyboard.caretToEnd()
        let grid = try keyboard.pixels()

        // Assert
        #expect(chips.count == 3)
        for chip in chips {
            #expect(chip.rect.minX >= 0 && chip.rect.maxX <= width)
            #expect(chip.rect.minY >= 0 && chip.rect.maxY <= height, "chip \(chip.rect) in field of height \(height)")
            let row = stride(from: chip.rect.minX + 1.5, to: chip.rect.maxX - 1.5, by: 0.5).map { grid.colour(atPoint: CGPoint(x: $0, y: chip.rect.midY)) }
            #expect(row.contains { ComposerKeyboard.looks($0, like: .inlineCodeFill) }, "no chip fill along \(chip.rect)")
        }
        for (line, next) in zip(chips, chips.dropFirst()) {
            #expect(next.rect.minY >= line.rect.maxY + 0.5)
        }
        let first = try #require(chips.first)
        let last = try #require(chips.last)
        keyboard.select(NSRange(location: 0, length: 0))
        #expect(abs(try #require(keyboard.view.caretRect()).minX - first.rect.minX - 4) < 0.5)
        keyboard.caretToEnd()
        #expect(abs(last.rect.maxX - (try #require(keyboard.view.caretRect()).minX) - 4) < 0.5)
        #expect(keyboard.sent.html == "<code>\(word)</code>")
    }

    /// A code block draws its box behind its lines across the field's whole width, reaching past its first and last
    /// lines into its padding, so its own background shows past the end of its text, and is sent as preformatted code.
    @Test func codeBlockDrawsItsBoxAcrossTheWidth() throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type("```")
        keyboard.press(.returnKey)
        keyboard.type("let a = 1\nlet b = 2")
        let boxes = keyboard.marks.filter { $0.kind == .codeBox }
        let grid = try keyboard.pixels()
        let box = try #require(boxes.first)

        // Assert
        #expect(boxes.count == 1)
        let column = keyboard.view.bounds.insetBy(dx: keyboard.view.textContainerOrigin.x, dy: 0)
        #expect(abs(box.rect.minX - column.minX) <= 1 && abs(box.rect.maxX - column.maxX) <= 1)
        #expect(ComposerKeyboard.looks(grid.colour(atPoint: CGPoint(x: box.rect.maxX - 6, y: box.rect.midY)), like: .codeBlockFill), "\(grid.colour(atPoint: CGPoint(x: box.rect.maxX - 6, y: box.rect.midY))) at \(box.rect)")
        var lines = (top: CGFloat.greatestFiniteMagnitude, bottom: CGFloat(0))
        let layout = try #require(keyboard.view.textLayoutManager)
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            lines = (min(lines.top, fragment.layoutFragmentFrame.minY), max(lines.bottom, fragment.layoutFragmentFrame.maxY))
            return true
        }
        let origin = keyboard.view.textContainerOrigin.y
        #expect(box.rect.minY < origin + lines.top && box.rect.maxY > origin + lines.bottom, "\(box.rect)")
        #expect(keyboard.sent.html == "<pre><code>let a = 1\nlet b = 2</code></pre>")
    }

    /// Bold, italic, underline and strikethrough show in the text the box draws (its font traits and line styles) and
    /// are sent with their tags.
    @Test func characterStylesShowAndAreSent() throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("word")

        // Act
        keyboard.select(NSRange(location: 0, length: 4))
        for format in [ComposerFormat.bold, .italic, .underline, .strikethrough] {
            keyboard.shortcut(for: format)
        }
        let storage = try #require(keyboard.view.storage)
        let font = try #require(storage.fontAttributes(in: NSRange(location: 1, length: 1))[.font] as? NSFont)
        let traits = font.fontDescriptor.symbolicTraits

        // Assert
        #expect(traits.contains(.bold) && traits.contains(.italic))
        #expect((storage.fontAttributes(in: NSRange(location: 1, length: 1))[.underlineStyle] as? Int) == NSUnderlineStyle.single.rawValue)
        #expect((storage.fontAttributes(in: NSRange(location: 1, length: 1))[.strikethroughStyle] as? Int) == NSUnderlineStyle.single.rawValue)
        let html = try #require(keyboard.sent.html)
        #expect(["<strong>", "<em>", "<u>", "<del>"].allSatisfy { html.contains($0) }, "\(html)")
    }

    /// A list typed with a nested item centres the nested item's bullet one level in, and the nested structure is what is
    /// sent: a list inside the first item.
    @Test func nestedItemDrawsOneStepInAndIsSentNested() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("- fruit\napples")

        // Act
        keyboard.press(.tab)
        let marks = keyboard.marks
        let step = ComposerTypography.standard.nestedListIndent(depth: 1)
        let font = keyboard.view.typingAttributes[.font] as? NSFont ?? .systemFont(ofSize: 15)
        let centres = zip(marks, keyboard.markers).map { $0.rect.minX + NSAttributedString(string: $1, attributes: [.font: font]).size().width / 2 }

        // Assert
        #expect(keyboard.markers == ["\u{2022}", "\u{25E6}"])
        #expect(centres.count == 2 && abs(centres[1] - centres[0] - step) < 0.5)
        #expect(keyboard.document == RichDocument(blocks: [.list(.bulleted, items: [[.paragraph([.text("fruit")]), .list(.bulleted, items: [[.paragraph([.text("apples")])]])]])]))
        let html = keyboard.sent.html ?? ""
        #expect(html.hasPrefix("<ul><li>") && html.contains("fruit") && html.contains("<ul><li>apples</li></ul></li></ul>"), "\(html)")
        #expect(keyboard.sent.body.hasPrefix("- fruit") && keyboard.sent.body.hasSuffix("\n  - apples"), "\(keyboard.sent.body)")
    }

    /// A draft holding a nested list, a quote and a code block comes back drawn as it was: the numbers, the nested
    /// bullet, the bar and the box.
    @Test func restoredDraftIsDrawnAsItWillBeSent() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        let draft = RichDocument(blocks: [
            .list(.numbered(start: .one), items: [[.paragraph([.text("a")]), .list(.bulleted, items: [[.paragraph([.text("b")])]])], [.paragraph([.text("c")])]]),
            .quote([.paragraph([.text("q")])]),
            .codeBlock(.unspecified, UserText("x = 1")),
        ])

        // Act
        keyboard.view.setDocument(draft)
        let kinds = keyboard.marks.map(\.kind)

        // Assert
        #expect(keyboard.document == draft)
        #expect(keyboard.markers == ["1.", "\u{25E6}", "2."])
        #expect(kinds.contains(.quoteBar) && kinds.contains(.codeBox))
    }

    /// VoiceOver hears the caret's block as it enters it and its place in a list, and "Plain text" when it leaves for a
    /// plain line; the field's text carries the list attributes VoiceOver reads a line by.
    @Test func voiceOverSaysTheBlockAndTheListPlace() throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        let poster = RecordingPoster()
        keyboard.view.accessibilityPoster = poster
        keyboard.view.screenReader = RunningScreenReader()

        // Act
        keyboard.type("1. one\ntwo")
        keyboard.press(.returnKey, [.shift])
        keyboard.press(.returnKey, [.shift])
        let attributed = try #require(keyboard.view.accessibilityAttributedString(for: NSRange(location: 4, length: 3)))
        let prefix = try AttributedString(attributed, including: \.listItemAccessibility).runs.first?.listItemPrefix

        // Assert
        #expect(poster.announcements.contains("Numbered list, item 1 of 1"))
        #expect(poster.announcements.contains("Numbered list, item 2 of 2"))
        #expect(poster.announcements.last == "Plain text")
        #expect(poster.announcements.filter { $0 == "Plain text" }.count == 1, "\(poster.announcements)")
        #expect(prefix == "2. ")
    }
}

/// `AXListItemPrefix`, read as its text (the test's reading of what VoiceOver gets for a list line).
nonisolated enum ListItemPrefixAttribute: ObjectiveCConvertibleAttributedStringKey {
    /// The prefix's text.
    typealias Value = String
    /// The attributed prefix.
    typealias ObjectiveCValue = NSObject
    /// `AXListItemPrefix`.
    static let name = "AXListItemPrefix"

    /// Never written.
    static func objectiveCValue(for value: String) throws -> NSObject {
        NSString(string: value)
    }

    /// The text of the prefix.
    static func value(for object: NSObject) throws -> String {
        (object as? NSAttributedString)?.string ?? ""
    }
}

extension AttributeScopes {
    /// The list attributes VoiceOver reads a line by.
    nonisolated struct ListItemAccessibilityAttributes: AttributeScope {
        /// `AXListItemPrefix`.
        let listItemPrefix: ListItemPrefixAttribute
    }

    /// The scope.
    nonisolated var listItemAccessibility: ListItemAccessibilityAttributes.Type {
        ListItemAccessibilityAttributes.self
    }
}

extension AttributeDynamicLookup {
    /// Dynamic member lookup for the scope.
    nonisolated subscript<T: AttributedStringKey>(dynamicMember keyPath: KeyPath<AttributeScopes.ListItemAccessibilityAttributes, T>) -> T {
        self[T.self]
    }
}
