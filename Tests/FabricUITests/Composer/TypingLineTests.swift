import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestTime
import FabricUI
import Testing

/// The typing line in the composer's strip (DESIGN.md C59): names in Semibold `bodyText`, the 4 pt dots that pulse and
/// hold still under Reduce Motion, the strip it never resizes, the Return hint it wins over, and its VoiceOver value and
/// announcement.
@MainActor
struct TypingLineTests {
    /// Ben Ortiz, Ava Chen and Maya Lindqvist, typing.
    static func members(_ count: Int) throws -> [TypingMember] {
        try ["Ben Ortiz", "Ava Chen", "Maya Lindqvist"].prefix(count).enumerated().map { index, name in
            TypingMember(user: try UserId("@t\(index):fabric.test"), name: .named(UserText(name)))
        }
    }

    @Test func fitsSimilarNamesOnBothSidesOfTheirMeasuredBreakpoint() throws {
        // Arrange
        let line = TypingLineView(frame: NSRect(x: 0, y: 0, width: 400, height: 16))
        let names = try ["Alexandros", "Alexandra"].enumerated().map { index, name in
            TypingMember(user: try UserId("@a\(index):fabric.test"), name: .named(UserText(name)))
        }
        // Act
        line.show(names)
        let required = ceil(line.preferredWidth)
        for width in [required, required - 1, required - 30] {
            line.setFrameSize(NSSize(width: width, height: 16))
            line.layoutSubtreeIfNeeded()
            let text = Self.withoutIsolates(line.words.stringValue)
            // Assert
            #expect(text.contains("are typing"))
            if width == required {
                #expect(text.contains("Alexandros and Alexandra"))
            } else {
                #expect(text.contains("s and Alex") && text.contains("a are typing"))
            }
        }
    }

    /// The font and colour of `line` at the first character of `word`.
    static func look(of word: String, in line: NSAttributedString) -> (NSFont?, NSColor?) {
        let range = (line.string as NSString).range(of: word)
        let attributes = line.fontAttributes(in: NSRange(location: range.location, length: 1))
        return (attributes[.font] as? NSFont, attributes[.foregroundColor] as? NSColor)
    }

    /// Each name is 12 pt Semibold `bodyText`; the rest of the line is 12 pt Regular `metaText` (C59, `typingLine`).
    @Test func typingNamesAreSemiboldBodyText() throws {
        // Arrange
        let line = TypingLineView(frame: NSRect(x: 0, y: 0, width: 400, height: 16))

        // Act
        line.show(try Self.members(2))
        let (first, firstColour) = Self.look(of: "Ben Ortiz", in: line.attributedText)
        let (second, secondColour) = Self.look(of: "Ava Chen", in: line.attributedText)
        let (rest, restColour) = Self.look(of: "typing", in: line.attributedText)

        // Assert
        let semibold = NSFontManager.shared.weight(of: FabricFont.font(size: 12, weight: .semibold, design: .standard))
        #expect(first.map { NSFontManager.shared.weight(of: $0) } == semibold)
        #expect(second.map { NSFontManager.shared.weight(of: $0) } == semibold)
        #expect(first?.pointSize == 12 && rest?.pointSize == 12)
        #expect(rest.map { NSFontManager.shared.weight(of: $0) } != semibold)
        #expect(firstColour == FabricColor.color(.bodyText) && secondColour == FabricColor.color(.bodyText))
        #expect(restColour == FabricColor.color(.metaText))
    }

    /// The dots are three 4 pt dots before the words, pulsing while motion is standard and still at 60 percent under
    /// Reduce Motion (`typingDotsAreStillUnderReduceMotion`).
    @Test func typingDotsAreStillUnderReduceMotion() throws {
        // Arrange
        let line = TypingLineView(frame: NSRect(x: 0, y: 0, width: 400, height: 16))
        line.show(try Self.members(1))
        let moving = line.dots.dots.map { $0.animationKeys() ?? [] }

        // Act
        line.options = DisplayOptions(motion: .reduced)
        let still = line.dots.dots

        // Assert
        #expect(moving.allSatisfy { !$0.isEmpty })
        #expect(still.allSatisfy { ($0.animationKeys() ?? []).isEmpty })
        #expect(still.allSatisfy { $0.opacity == FabricMotion.reducedTypingOpacity })
        #expect(line.dots.frame.size == CGSize(width: 16, height: 4))
    }

    /// VoiceOver reads the line as its value without the ellipsis, and a change of who types is announced in those
    /// words by the window's typing announcer, at low priority so it never interrupts, once, only while the conversation
    /// holds focus (DESIGN.md 3.32.6); the line itself posts nothing, and nobody typing leaves no value.
    @Test func typingLineIsAPoliteLiveRegion() throws {
        // Arrange
        let line = TypingLineView(frame: NSRect(x: 0, y: 0, width: 400, height: 16))
        let poster = RecordingPoster()
        let focus = ScriptedConversationFocus()
        focus.inConversation = false
        let announcer = TypingAnnouncer(clock: TimeSourceInstantClock(ManualTimeSource().timeSource), screenReader: RunningScreenReader(), poster: poster) {
            focus.inConversation
        }
        func show(_ members: [TypingMember]) {
            line.show(members)
            announcer.typingChanged(TypingLine.spoken(of: members), from: line)
        }

        // Act
        show(try Self.members(1))
        let unfocused = poster.announcements
        focus.inConversation = true
        show(try Self.members(2))
        show(try Self.members(2))
        let value = line.accessibilityValue() as? String
        show([])

        // Assert
        #expect(unfocused.isEmpty)
        #expect(poster.announcements.map(Self.withoutIsolates) == ["Ben Ortiz and Ava Chen are typing"])
        #expect(poster.priorities == [.low])
        #expect(poster.posts.isEmpty)
        #expect(value.map(Self.withoutIsolates) == "Ben Ortiz and Ava Chen are typing")
        #expect(line.accessibilityValue() == nil)
        #expect(line.isAccessibilityElement() && line.accessibilityRole() == .staticText)
    }

    /// The strip is always reserved: the composer is as tall, and the strip as high, with the line as without it
    /// (`typingLineReservesItsStrip`).
    @Test func typingLineReservesItsStrip() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let quiet = (surface.accessoryHeight(cardHeight: 700), surface.strip.frame)

        // Act
        surface.showTyping(try Self.members(2))
        ComposerSurfaceTests.lay(surface)
        let typing = (surface.accessoryHeight(cardHeight: 700), surface.strip.frame, surface.typingLine.isHidden)
        surface.showTyping([])
        ComposerSurfaceTests.lay(surface)

        // Assert
        #expect(typing.0 == quiet.0)
        #expect(typing.1 == quiet.1)
        #expect(!typing.2)
        #expect(surface.strip.frame == quiet.1)
        #expect(surface.typingLine.isHidden)
    }

    /// With text in the box the Return hint shows; when it and the typing line cannot both fit with 16 pt between them
    /// the hint hides and the line stays, and it comes back once nobody types (`typingLineWinsOverReturnHint`).
    @Test func typingLineWinsOverReturnHint() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, width: 420)
        fixture.controller.textView.insertText("hello", replacementRange: NSRange(location: 0, length: 0))
        ComposerSurfaceTests.lay(surface)
        let hintBefore = surface.returnHint.isHidden

        // Act
        surface.showTyping(try Self.members(2))
        ComposerSurfaceTests.lay(surface)
        let crowded = (surface.returnHint.isHidden, surface.typingLine.isHidden, surface.typingLine.frame.width)
        surface.showTyping([])
        ComposerSurfaceTests.lay(surface)

        // Assert
        #expect(!hintBefore)
        #expect(crowded.0)
        #expect(!crowded.1)
        #expect(crowded.2 > 0)
        #expect(!surface.returnHint.isHidden)
    }

    /// `text` without the bidirectional isolates the localised line wraps a name in.
    static func withoutIsolates(_ text: String) -> String {
        String(text.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }.map(Character.init))
    }
}
