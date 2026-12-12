import AppKit
import FabricCore
import FabricRichText
import FabricUI
import Testing

/// The owner's fourth report of 2026-11-18: ⌘B did nothing. Slack's keys are posted to the box's window as key
/// equivalents, the way the application hands them to its key window before its menu bar; each toggles its format on a
/// selection and again off, and as the typing state with nothing selected; the bar and the Format menu show each with
/// its key.
@MainActor
@Suite
struct ComposerFormatKeysTests {
    /// The inline formats with the style each sets.
    nonisolated static let inline: [(ComposerFormat, InlineStyle)] = [
        (.bold, .bold), (.italic, .italic), (.underline, .underline), (.strikethrough, .strikethrough), (.inlineCode, .code),
    ]

    /// Each of Slack's keys turns its format on over a selection and off again, and the bar's formats follow.
    @Test(arguments: [ComposerFormat.bold, .italic, .underline, .strikethrough, .inlineCode, .bulletedList, .numberedList, .quote, .codeBlock])
    func eachKeyTogglesItsFormatOnTheSelection(_ format: ComposerFormat) {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("some words")
        keyboard.select(NSRange(location: 0, length: 4))
        let before = keyboard.document

        // Act
        let taken = keyboard.shortcut(for: format)
        let on = keyboard.view.formatsCoveringSelection()
        let formatted = keyboard.document
        keyboard.shortcut(for: format)
        let off = keyboard.view.formatsCoveringSelection()

        // Assert
        #expect(taken)
        #expect(on.contains(format))
        #expect(formatted != before)
        #expect(!off.contains(format))
        #expect(keyboard.document == before)
    }

    /// Reassignment, clear and reset each change the keys that reach a real composer action; Divider has no key, as in Slack.
    @Test(arguments: ComposerFormat.allCases.filter { $0 != .divider })
    func reassignmentFollowsTheFocusedComposer(_ format: ComposerFormat) throws {
        // Arrange
        let bindings = ShortcutBindings()
        let keyboard = ComposerKeyboard(bindings: bindings)
        defer { keyboard.close() }
        keyboard.type("some words")
        keyboard.select(NSRange(location: 0, length: 4))
        let command = ComposerShortcuts.command(for: format)
        let original = try #require(command.defaultKeys.first)
        let custom = MenuKeyEquivalent("j", [.control, .option, .command])
        let before = keyboard.document
        let effect = {
            format == .link ? keyboard.actions.requests.count : (keyboard.view.formatsCoveringSelection().contains(format) ? 1 : 0)
        }

        // Act
        let assigned = bindings.set([custom], for: command)
        keyboard.shortcut(original.key, keyCode: 0, original.modifiers.mask)
        let oldEffect = effect()
        keyboard.shortcut(custom.key, keyCode: 38, custom.modifiers.mask)
        let changedEffect = effect()
        let changedDocument = keyboard.document
        bindings.set([], for: command)
        keyboard.shortcut(custom.key, keyCode: 38, custom.modifiers.mask)
        let clearedEffect = effect()
        bindings.set(command.defaultKeys, for: command)
        keyboard.shortcut(original.key, keyCode: 0, original.modifiers.mask)
        let restoredEffect = effect()

        // Assert
        #expect(assigned == .available, "\(command.id)")
        #expect(oldEffect == 0, "\(command.id)")
        #expect(changedEffect == 1 && clearedEffect == 1, "\(command.id)")
        #expect(restoredEffect == (format == .link ? 2 : 0), "\(command.id)")
        #expect(format == .link ? changedDocument == before : changedDocument != before, "\(command.id)")
        #expect(keyboard.document == before, "\(command.id)")
    }

    /// With nothing selected an inline key is a typing state: what is typed next takes the format, and the key again
    /// turns it off for what follows; the bar hears of each change.
    @Test(arguments: inline)
    func withNothingSelectedTheKeyIsATypingState(_ format: ComposerFormat, _ style: InlineStyle) {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        var heard = 0
        keyboard.view.formatsChanged = { heard += 1 }

        // Act
        keyboard.shortcut(for: format)
        let shown = keyboard.view.formatsCoveringSelection()
        let heardOn = heard
        keyboard.type("on")
        keyboard.shortcut(for: format)
        keyboard.type(" off")

        // Assert
        #expect(shown.contains(format))
        #expect(heardOn > 0)
        #expect(keyboard.document == RichDocument(blocks: [.paragraph([.styled(style, [.text("on")]), .text(" off")])]))
    }

    /// ⇧⌘U asks for a link on the selection, as Add Link… does.
    @Test func shiftCommandUAsksForALink() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("site")
        keyboard.select(NSRange(location: 0, length: 4))

        // Act
        let taken = keyboard.shortcut(for: .link)

        // Assert
        #expect(taken)
        #expect(keyboard.actions.requests == ["link"])
    }

    /// The keys belong to the box only while it has the keyboard: elsewhere they reach the menu bar, so ⇧⌘U there
    /// marks the conversation and ⌘B does nothing to the box.
    @Test func keysActOnlyWhileTheBoxHasTheKeyboard() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("word")
        keyboard.select(NSRange(location: 0, length: 4))
        keyboard.window.makeFirstResponder(nil)
        let before = keyboard.document

        // Act
        let bold = keyboard.shortcut(for: .bold)
        let link = keyboard.shortcut(for: .link)

        // Assert
        #expect(!bold && !link)
        #expect(keyboard.document == before)
        #expect(keyboard.actions.requests.isEmpty)
    }

    /// A key's format is one undo step, and redo puts it back.
    @Test func aKeysFormatIsOneUndo() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("word")
        let plain = keyboard.document
        keyboard.select(NSRange(location: 0, length: 4))

        // Act
        keyboard.shortcut(for: .bold)
        let bold = keyboard.document
        keyboard.undo.undo()
        let undone = keyboard.document
        keyboard.undo.redo()

        // Assert
        #expect(bold == RichDocument(blocks: [.paragraph([.styled(.bold, [.text("word")])])]))
        #expect(undone == plain)
        #expect(keyboard.document == bold)
    }

    /// The Format menu's items carry Slack's keys, each the box's own action, checked while its format is on at the
    /// selection; the bar's cells name the same keys.
    @Test func formatMenuShowsEachKeyAndState() throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("- item")
        keyboard.select(NSRange(location: 0, length: 4))
        keyboard.shortcut(for: .bold)
        let built = MainMenuBuilder.build().menu
        let format = try #require(built.items.first { $0.title == "Format" }?.submenu)
        let formatIDs = Set(ComposerFormat.allCases.map { ComposerShortcuts.command(for: $0).id })
        let items = format.items.filter { item in
            (item.representedObject as? String).map { formatIDs.contains($0) } ?? false
        }

        // Act
        let checked = items.filter { item in
            _ = keyboard.view.validateMenuItem(item)
            return item.state == .on
        }.map(\.title)

        // Assert
        let byTitle = Dictionary(grouping: items, by: \.title)
        let expected: [String: ComposerFormat] = [
            "Bold": .bold, "Italic": .italic, "Underline": .underline, "Strikethrough": .strikethrough, "Add Link…": .link, "Inline Code": .inlineCode,
            "Quote": .quote, "Bulleted List": .bulletedList, "Numbered List": .numberedList, "Code Block": .codeBlock,
        ]
        #expect(Set(byTitle.keys) == Set(expected.keys))
        for (title, composerFormat) in expected {
            let matches = try #require(byTitle[title])
            #expect(matches.count == 1, "\(title)")
            #expect(matches.first.flatMap(MenuKeyEquivalent.init(of:)) == composerFormat.keyEquivalent, "\(title)")
            let shown = composerFormat.keyEquivalent.description.uppercased()
            #expect(composerFormat.label.uppercased().hasSuffix(shown), "\(composerFormat.label) lacks \(shown)")
        }
        for item in items {
            let action = try #require(item.action)
            #expect(keyboard.view.responds(to: action), "\(item.title)")
        }
        #expect(Set(checked) == ["Bold", "Bulleted List"])
    }

    @Test(arguments: [ComposerFormat.codeBlock, .inlineCode])
    func togglingCodeTwiceRestoresLinksAndEmphasis(_ code: ComposerFormat) {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.paste(.plain("**Bold** and [link](https://example.org) with _emphasis_"), changeCount: 1)
        let original = keyboard.document
        keyboard.select(NSRange(location: 0, length: keyboard.view.string.utf16.count))

        // Act
        keyboard.view.applyFormat(code, sender: nil)
        let coded = keyboard.document
        keyboard.view.applyFormat(code, sender: nil)

        // Assert
        #expect(coded != original)
        #expect(keyboard.document == original)
    }

    @Test(arguments: ["# Heading\n\nBody", "Before `sample` after", "Before\n\n```js\ncode\n```\n\nAfter"])
    func boldAcrossDifferentTypefacesOnlyCountsTextItCanChange(_ draft: String) {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.paste(.plain(draft), changeCount: 1)
        keyboard.select(NSRange(location: 0, length: keyboard.view.string.utf16.count))
        let original = keyboard.document

        // Act
        keyboard.view.toggleComposerBold(nil)
        let active = keyboard.view.formatsCoveringSelection()
        keyboard.view.toggleComposerBold(nil)

        // Assert
        #expect(active.contains(.bold))
        #expect(keyboard.document == original)
    }
}
