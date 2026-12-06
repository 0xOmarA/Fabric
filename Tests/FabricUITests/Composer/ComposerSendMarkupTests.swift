import AppKit
import FabricCore
import FabricJSON
import FabricRichText
import FabricSync
import FabricUI
import Testing

/// Text that reached the box whole is sent with Slack's markup applied.
@MainActor
struct ComposerSendMarkupTests {
    /// Marks, an emoji name, a quote line and a fence inserted in one piece are sent formatted, as Slack sends them.
    @Test func textInsertedWholeIsSentWithSlacksMarkup() async throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let pasted = "*b* _i_ ~s~ :clipboard: done\n> quoted\n```\nlet x = 1\n```"
        fixture.controller.textView.insertText(pasted, replacementRange: NSRange(location: NSNotFound, length: 0))

        // Act
        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        let content = try #require(fixture.sender.sent.first?.content)

        // Assert
        #expect(content["formatted_body"] == .string(
            "<p><strong>b</strong> <em>i</em> <del>s</del> 📋 done</p><blockquote>quoted</blockquote><pre><code>let x = 1</code></pre>"))
    }

    /// With formatting as you type off, the markup is sent as typed.
    @Test func markupStaysWithFormattingOff() async throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        fixture.controller.textView.shortcutSettings = .off
        fixture.controller.textView.insertText("*b* :clipboard: done", replacementRange: NSRange(location: NSNotFound, length: 0))

        // Act
        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        let content = try #require(fixture.sender.sent.first?.content)

        // Assert
        #expect(content["body"] == "*b* :clipboard: done")
        #expect(content["formatted_body"] == nil)
    }
}
