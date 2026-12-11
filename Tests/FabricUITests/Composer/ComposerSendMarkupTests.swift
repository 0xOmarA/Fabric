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

    @Test(arguments: ["*important*", "_name_", ":smile:", "`literal`", "~~removed~~"])
    func undoingFormattingSurvivesSend(_ literal: String) async throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let window = ComposerSurfaceBehaviourTests.window()
        defer { window.close() }
        window.contentView?.addSubview(surface)
        let view = fixture.controller.textView
        window.makeFirstResponder(view)
        fixture.type(literal)
        #expect(view.string != literal)
        view.undoManager?.undo()
        #expect(view.string == literal)
        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        let content = try #require(fixture.sender.sent.first?.content)
        #expect(content["body"] == .string(literal))
        #expect(content["formatted_body"] == nil)
    }

    @Test func pastedCodeEndsAtTheClosingFenceEvenWithoutAFinalNewline() async throws {
        let fixture = ComposerControllerFixture()
        let view = fixture.controller.textView
        view.paste(.plain("```swift\nlet x = 42\n```"), changeCount: 0)
        #expect(view.string == "let x = 42")
        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        let content = try #require(fixture.sender.sent.first?.content)
        #expect(content["formatted_body"] == .string("<pre><code class=\"language-swift\">let x = 42</code></pre>"))
    }

    @Test func plainPasteInheritsTheSelectionAndInsertionStyles() async throws {
        let fixture = ComposerControllerFixture()
        let view = fixture.controller.textView
        view.toggleComposerBold(nil)
        fixture.type("first middle")
        view.setSelectedRange(NSRange(location: 6, length: 6))
        view.paste(.plain("second"), changeCount: 1)
        view.paste(.plain(" third"), changeCount: 2)
        fixture.type(" end")
        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        let content = try #require(fixture.sender.sent.first?.content)
        #expect(content["formatted_body"] == .string("<strong>first second third end</strong>"))
    }

    @Test(arguments: [
        ("> one\n>\n> three", "<blockquote>one<br><br>three</blockquote>"),
        ("- outer\n  - inner\n  - second\n- next", "<ul><li><p>outer</p><ul><li>inner</li><li>second</li></ul></li><li>next</li></ul>"),
        ("[Site](https://example.org/a_(b))", "<a href=\"https://example.org/a_(b)\">Site</a>"),
    ])
    func pastedStructureSurvivesSend(_ source: String, expected: String) async throws {
        // Arrange
        let fixture = ComposerControllerFixture()

        // Act
        fixture.controller.textView.paste(.plain(source), changeCount: 1)
        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        let content = try #require(fixture.sender.sent.first?.content)

        // Assert
        #expect(content["formatted_body"] == .string(expected))
    }

    @Test func codeKeepsLiteralMarkupAndReplacesSelectedTextWithTheURL() async throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let view = fixture.controller.textView
        view.toggleComposerCodeBlock(nil)
        fixture.type("**bold** old")
        view.setSelectedRange(NSRange(location: 9, length: 3))

        // Act
        view.paste(.plain("https://example.org"), changeCount: 1)
        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        let content = try #require(fixture.sender.sent.first?.content)

        // Assert
        #expect(content["formatted_body"] == .string("<pre><code>**bold** https://example.org</code></pre>"))
    }
}
