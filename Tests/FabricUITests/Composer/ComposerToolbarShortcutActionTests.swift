import AppKit
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Testing

/// Rebound shortcuts invoke the real composer controls on a hidden window.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ComposerToolbarShortcutActionTests {
    /// Formatting visibility, commands, mentions and emoji use the composer they were invoked from.
    @Test func assignedWritingToolsUseTheComposer() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let keys = Self.window(for: surface, fixture: fixture)
        defer { keys.window.close() }
        let editor = fixture.controller.textView

        let formatting = try keys.press(ComposerControlCommand.toggleFormatting.shortcut)
        let formatsHidden = !surface.formattingShown
        let commands = try keys.press(ComposerControlCommand.slashCommands.shortcut)
        let slash = editor.string
        editor.clear()
        let mention = try keys.press(ComposerControlCommand.mention.shortcut)
        let mentionText = editor.string
        let emoji = try keys.press(ComposerControlCommand.emoji.shortcut)

        #expect(formatting && formatsHidden)
        #expect(commands && slash == "/")
        #expect(mention && mentionText == "@")
        #expect(emoji && fixture.controller.emojiPicker?.isShown == true)
    }

    /// Photos use the existing chooser. The other attachment tools reach their original host actions.
    @Test func assignedAttachmentToolsUseTheComposer() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let keys = Self.window(for: surface, fixture: fixture)
        defer { keys.window.close() }
        let file = try TestScratch.newFolder(named: "attachments").appending(path: "shortcut.jpg")
        let composer = fixture.controller
        let plusButton = surface.plusButton
        var openedVisualChooser = false
        var stickers = false
        var location = false
        surface.choose = { visual, _, answer in
            openedVisualChooser = visual
            answer([file])
        }
        surface.chooseSticker = { sender, anchor in
            stickers = sender === composer && anchor === plusButton
        }
        surface.shareLocation = { sender in location = sender === composer }

        let photos = try keys.press(ComposerControlCommand.photos.shortcut)
        let added = fixture.controller.attachments
        let stickerKey = try keys.press(ComposerControlCommand.stickers.shortcut)
        let locationKey = try keys.press(ComposerControlCommand.location.shortcut)
        // A keyboard removal must act on a visible chip. The synthetic chooser
        // returned within this turn, before AppKit could lay out the new tray.
        ComposerSurfaceTests.lay(surface)
        let chip = try #require(surface.chips.first)
        let tookFocus = keys.window.makeFirstResponder(chip.remove)
        #expect(chip.remove.visibleRect.contains(CGPoint(x: chip.remove.bounds.midX, y: chip.remove.bounds.midY)))
        let removed = try keys.press(ComposerControlCommand.removeAttachment.shortcut)

        #expect(photos && openedVisualChooser && added == [.file(file)])
        #expect(stickerKey && stickers)
        #expect(locationKey && location)
        #expect(tookFocus && removed && fixture.controller.attachments.isEmpty)
    }

    @Test func attachmentMenuKeepsWritingActionsAndHandlesADoubleClick() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let keys = Self.window(for: surface, fixture: fixture)
        defer { keys.window.close() }
        var requests: [Bool] = []
        surface.choose = { visual, _, _ in requests.append(visual) }
        let menu = surface.attachmentMenu()
        #expect(menu.items.map(\.title) == [
            "File", "List", "Text snippet", "More", "", "Record video clip", "Record audio clip", "", "Upload",
        ])
        let more = try checked(3, of: menu.items, "attachment submenu")
        #expect(more.submenu?.item(withTitle: "Photos…") != nil)
        #expect(more.submenu?.item(withTitle: "Commands") != nil)
        menu.performActionForItem(at: 1)
        #expect(fixture.controller.textView.formatsCoveringSelection().contains(.bulletedList))
        menu.performActionForItem(at: 2)
        #expect(fixture.controller.textView.formatsCoveringSelection().contains(.codeBlock))
        menu.performActionForItem(at: 8)
        surface.plusButton.performClick(nil)
        let card = try #require(MenuCard.showing(in: keys.window))
        let secondClick = try #require(card.doubleClickTrigger)
        card.close(.cancelled)
        secondClick(CGPoint(x: -100, y: -100))
        #expect(requests == [false])
        secondClick(surface.plusButton.convert(CGPoint(x: 14, y: 14), to: nil))
        #expect(requests == [false, false])
    }

    /// Two overflow commands present the menus built by their respective buttons, and Add shows its menu as a card.
    @Test func assignedMenuControlsOpenTheirOwnMenu() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, width: 356)
        let keys = Self.window(for: surface, fixture: fixture)
        defer { keys.window.close() }
        let commands: [ComposerControlCommand] = [.moreFormatting, .moreTools]
        let expected = [surface.formattingRow.moreMenu().items.map(\.title), surface.moreToolsMenu().items.map(\.title)]
        var opened: [[String]] = []

        let usedStandIn = MenuPopUpIsland.withStandIn({ menu in
            opened.append(menu.items.map(\.title))
            return false
        }) {
            for command in commands {
                let handled = try? keys.press(command.shortcut)
                #expect(handled == true)
            }
        }
        let addHandled = try keys.press(ComposerControlCommand.add.shortcut)
        let card = MenuCard.showing(in: keys.window)
        let addTitles = card?.view.cardMenu.items.map(\.title)
        card?.close(.cancelled)

        #expect(usedStandIn)
        #expect(expected.allSatisfy { !$0.isEmpty })
        #expect(opened == expected)
        #expect(addHandled && addTitles == surface.attachmentMenu().items.map(\.title))
    }

    /// Poll keys open and close the editor, change its options, remove the focused choice and start the draft.
    @Test func assignedPollControlsWriteAndStartThePoll() throws {
        let fixture = ComposerControllerFixture()
        let started = PollStarts()
        let surface = ComposerPollEditorTests.surface(fixture, started: started)
        let keys = Self.window(for: surface, fixture: fixture)
        defer { keys.window.close() }
        let expected = try #require(PollStartDraft(question: "Which day?", answers: ["Monday", "Tuesday"],
                                                  disclosure: .disclosed, allowsMultiple: true))

        #expect(try keys.press(ComposerControlCommand.poll.shortcut))
        let opened = fixture.controller.pollDraft != nil
        #expect(try keys.press(ComposerControlCommand.cancelPoll.shortcut))
        let cancelled = fixture.controller.pollDraft == nil
        #expect(try keys.press(ComposerControlCommand.poll.shortcut))
        fixture.type("Which day?")
        fixture.controller.setPollChoice(0, "Monday")
        fixture.controller.setPollChoice(1, "Tuesday")
        fixture.controller.setPollChoice(2, "Wednesday")
        ComposerSurfaceTests.lay(surface)
        #expect(try keys.press(ComposerControlCommand.pollUndisclosed.shortcut))
        let undisclosed = fixture.controller.pollDraft?.disclosure
        #expect(try keys.press(ComposerControlCommand.pollDisclosed.shortcut))
        #expect(try keys.press(ComposerControlCommand.pollMultipleAnswers.shortcut))
        let third = try #require(surface.pollRow.fields.first { $0.stringValue == "Wednesday" })
        let tookFocus = keys.window.makeFirstResponder(third)
        #expect(try keys.press(ComposerControlCommand.removePollChoice.shortcut))
        keys.window.makeFirstResponder(fixture.controller.textView)
        #expect(try keys.press(ComposerControlCommand.sendPoll.shortcut))

        #expect(opened && cancelled && tookFocus)
        #expect(undisclosed == .undisclosed)
        #expect(started.polls == [expected])
    }

    /// The assigned key clicks the real poll Options control with its poll-specific menu.
    @Test func assignedPollOptionsOpensThePollMenu() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerPollEditorTests.surface(fixture, started: PollStarts())
        let keys = Self.window(for: surface, fixture: fixture)
        defer { keys.window.close() }
        #expect(try keys.press(ComposerControlCommand.poll.shortcut))
        let options = surface.pollRow.options
        let originalMenu = try #require(options.menu)
        let expected = originalMenu.items.map(\.title)
        let click = PollOptionsClick(textCell: "", pullsDown: true)
        options.cell = click
        click.menu = originalMenu

        let handled = try keys.press(ComposerControlCommand.pollOptions.shortcut)

        #expect(handled && !expected.isEmpty && click.opened == expected)
    }

    /// Trust shortcuts take the action the current notice offers and refuse a review with no review control.
    @Test func assignedTrustControlsFollowTheirNotice() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let keys = Self.window(for: surface, fixture: fixture)
        defer { keys.window.close() }
        let person = try UserId("@test:example.org")
        let name = UserText("Test User")
        let id = try DeviceId("DEVICE")
        var reviews = 0
        var shown: [[UserId]] = []
        var dismissed: [Set<String>] = []
        surface.reviewDevices = { reviews += 1 }
        surface.showPeople = { shown.append($0) }
        surface.closeTrustLine = { dismissed.append($0) }

        surface.showTrust(ConversationTrust(changed: [], unsigned: [], unreadDevices: [UnreadDevicesOwner(user: person, name: name)]))
        _ = try keys.press(ComposerControlCommand.reviewDevices.shortcut)
        let reviewsWithoutControl = reviews
        surface.showTrust(ConversationTrust(changed: [HeldPerson(user: person, name: name, verified: true)], unsigned: []))
        #expect(try keys.press(ComposerControlCommand.reviewDevices.shortcut))
        surface.showTrust(ConversationTrust(changed: [], unsigned: [UnsignedDevicesOwner(user: person, name: name, devices: 1, deviceIDs: [id])]))
        #expect(try keys.press(ComposerControlCommand.showPeople.shortcut))
        #expect(try keys.press(ComposerControlCommand.dismissTrust.shortcut))

        #expect(reviewsWithoutControl == 0 && reviews == 1)
        #expect(shown == [[person]])
        #expect(dismissed == [["@test:example.org|DEVICE"]] && surface.trustRow.isHidden)
    }

    /// Mounts a surface at its requested width and registers its visible control actions.
    private static func window(for surface: ComposerSurfaceView, fixture: ComposerControllerFixture) -> ComposerShortcutActionWindow {
        let controls = ComposerControlCommand.allCases
        let root = NSView(frame: surface.frame)
        root.addSubview(surface)
        let keys = ComposerShortcutActionWindow(view: root, commands: controls.map(\.shortcut), isInScope: { true }) { command in
            controls.first { $0.shortcut.id == command.id }.flatMap { surface.action(for: $0) }
        }
        fixture.controller.window = keys.window
        keys.window.makeFirstResponder(fixture.controller.textView)
        ComposerSurfaceTests.lay(surface)
        return keys
    }
}

/// Records the native pop-up click without opening a menu in the user's session.
@MainActor
private final class PollOptionsClick: NSPopUpButtonCell {
    /// Titles in the menu a click would open.
    private(set) var opened: [String] = []

    /// Called when the button performs its click.
    override func performClick(_ sender: Any?) {
        opened = menu?.items.map(\.title) ?? []
    }

    /// Called when the button performs its click in its view.
    override func performClick(withFrame frame: NSRect, in controlView: NSView) {
        opened = menu?.items.map(\.title) ?? []
    }
}
