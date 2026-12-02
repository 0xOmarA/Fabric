import AppKit
import FabricCore
import FabricPresentation
import FabricStrings
import FabricUI
import Testing

/// The reason's line in the strip under the composer (DESIGN.md 3.11.11; the lead's decision of 2026-11-16): a `/kick`,
/// `/ban` or `/unban` with a reason in an encrypted conversation puts "The reason is not encrypted." in the Return
/// hint's place, read by VoiceOver with the field, because the reason goes into the membership event, which is never
/// encrypted (DC 9.4).
@MainActor
struct ModerationReasonLineTests {
    /// Each moderation command with a reason, in an encrypted conversation: the strip says the reason is not encrypted,
    /// and the field's VoiceOver help says the same.
    @Test(arguments: ["/kick @ava:example.org spamming the channel", "/ban @ava:example.org spam", "/unban @ava:example.org sorted out"])
    func aReasonTypedInAnEncryptedConversationSaysItIsNotEncrypted(_ typed: String) {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)

        // Act
        fixture.controller.textView.insertText(typed, replacementRange: NSRange(location: 0, length: 0))
        ComposerSurfaceTests.lay(surface)

        // Assert
        #expect(surface.returnHint.stringValue == L10n.moderationReasonNotEncrypted())
        #expect(!surface.returnHint.isHidden)
        #expect(fixture.controller.textView.accessibilityHelp() == L10n.moderationReasonNotEncrypted())
    }

    /// Without a reason, in a conversation that is not encrypted, or for another command, the strip keeps the Return
    /// hint; deleting the reason brings the hint back.
    @Test func noReasonOrAnUnencryptedConversationKeepsTheReturnHint() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let returnHint = ReturnHint(setting: fixture.controller.textView.returnSetting).text
        let field = fixture.controller.textView

        // Act
        field.insertText("/kick @ava:example.org", replacementRange: NSRange(location: 0, length: 0))
        ComposerSurfaceTests.lay(surface)
        let withoutReason = surface.returnHint.stringValue
        field.insertText(" spam", replacementRange: NSRange(location: (field.string as NSString).length, length: 0))
        ComposerSurfaceTests.lay(surface)
        let withReason = surface.returnHint.stringValue
        surface.show(subject: ComposerSubject(name: "design-review", glyph: .privateRoom, notEncrypted: true))
        ComposerSurfaceTests.lay(surface)
        let unencrypted = surface.returnHint.stringValue
        field.string = ""
        field.insertText("/me kicks @ava:example.org gently", replacementRange: NSRange(location: 0, length: 0))
        surface.show(subject: ComposerSubject(name: "design-review", glyph: .privateRoom, notEncrypted: false))
        ComposerSurfaceTests.lay(surface)
        let otherCommand = surface.returnHint.stringValue

        // Assert
        #expect(withoutReason == returnHint)
        #expect(withReason == L10n.moderationReasonNotEncrypted())
        #expect(unencrypted == returnHint)
        #expect(otherCommand == returnHint)
    }

    /// The reason's line never gives way to the typing line, which is cut instead: at 320 pt with three people typing,
    /// where the Return hint hides, the reason's line does not.
    @Test func theReasonLineStaysWhenPeopleType() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, width: 320)
        fixture.controller.textView.insertText("/ban @ava:example.org spam", replacementRange: NSRange(location: 0, length: 0))
        ComposerSurfaceTests.lay(surface)

        // Act
        surface.showTyping(try TypingLineTests.members(3))
        ComposerSurfaceTests.lay(surface)

        // Assert
        #expect(!surface.returnHint.isHidden)
        #expect(surface.returnHint.stringValue == L10n.moderationReasonNotEncrypted())
        #expect(!surface.typingLine.isHidden)
        #expect(surface.typingLine.frame.width > 0)
        #expect(surface.typingLine.frame.maxX + 16 <= surface.returnHint.frame.minX + 0.5 || surface.returnHint.frame.maxX + 16 <= surface.typingLine.frame.minX + 0.5)
    }
}
