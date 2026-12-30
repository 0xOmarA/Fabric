import AppKit
import FabricAccount
import FabricComponents
import FabricCore
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
@testable import FabricUI
import Testing
@testable import FabricPresentation

/// What the composer's surface does (DESIGN.md 3.11.7 to 3.11.9): the autocomplete panel's rows, the reply row's
/// preview, video chips, the placeholder under a composition, the notice row, the formatting row, the Add menu, chip
/// removal, Mention and Commands, and Send in a window that is not key.
@MainActor
struct ComposerSurfaceBehaviourTests {
    /// A titled window `width` wide that is never ordered on screen.
    static func window(width: CGFloat = 900) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 100, y: 100, width: width, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    @Test func undoingAClearedMessageBringsBackSendAndTheReturnHint() throws {
        let fixture = ComposerControllerFixture()
        let window = Self.window()
        defer { window.close() }
        fixture.controller.window = window
        let surface = ComposerSurfaceTests.surface(fixture)
        window.contentView?.addSubview(surface)
        let view = fixture.controller.textView
        try #require(window.makeFirstResponder(view))
        let undo = try #require(view.undoManager)
        view.paste(.plain("Where should I leave the tablet?"), changeCount: 1)
        view.selectAll(nil)
        fixture.pressBackspace()
        try #require(view.string.isEmpty && !surface.sendButton.isTinted)
        let edits = view.statistics.reactions

        undo.undo()
        ComposerSurfaceTests.lay(surface)
        #expect(view.string == "Where should I leave the tablet?")
        #expect(surface.sendButton.isTinted && !surface.returnHint.isHidden)
        #expect(view.statistics.reactions == edits + 1)
        undo.redo()
        ComposerSurfaceTests.lay(surface)
        #expect(view.string.isEmpty && !surface.sendButton.isTinted && surface.returnHint.isHidden)
        #expect(view.statistics.reactions == edits + 2)
    }

    @Test(arguments: [true, false])
    func departingOrSwitchingComposerCancelsPendingRecording(departure: Bool) async {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, width: 460, formatting: false)
        var answers: [URL?] = []
        let clip = ComposerClip(video: false) { answers.append($0) }
        fixture.controller.clip = clip

        if departure {
            fixture.controller.dismissSuggestions()
        } else {
            surface.bind(nil)
        }
        #expect(answers == [nil])
        // The task scheduled by the menu could start after the composer went away.
        await clip.show(in: Self.window())
        #expect(answers == [nil])
    }

    /// The conversation surface sizes its scrolling field to the wrapped chips that TextKit actually lays out: the
    /// alphabet in the sent message's 13 pt code takes three lines of the 155 pt surface.
    @Test func wrappedInlineCodeFitsTheComposerViewport() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, width: 155, formatting: false)
        let view = fixture.controller.textView

        fixture.type("`abcdefghijklmnopqrstuvwxyz`")
        ComposerSurfaceTests.lay(surface)

        let scroll = try #require(view.enclosingScrollView)
        let chips = view.currentMarks().filter { $0.kind == .inlineCode }
        let last = try #require(chips.last)

        #expect(chips.count == 3)
        #expect(scroll.contentView.bounds.height >= last.rect.maxY)
    }

    /// Ledger C-437: the people list stays where it opened while the person types the query; it hangs from the query's
    /// "@", not from the moving caret (it slid 9 pt between "@" and "@fi").
    @Test func suggestionsStayWhereTheyOpenedWhileTyping() async throws {
        let fixture = ComposerControllerFixture(suggestions: ListSuggestions(names: ["Alice", "Alfred", "Bob"]))
        let window = Self.window()
        fixture.controller.window = window
        let surface = ComposerSurfaceTests.surface(fixture)
        window.contentView?.addSubview(surface)
        ComposerSurfaceTests.lay(surface)
        fixture.type("Ask @")
        await fixture.controller.autocompleteSettled()
        let opened = fixture.controller.autocompletePanel.frame

        fixture.type("al")
        await fixture.controller.autocompleteSettled()
        let typed = fixture.controller.autocompletePanel.frame
        window.close()

        #expect(opened.width > 0 && typed.width > 0, "the list did not show: \(opened), \(typed)")
        #expect(abs(typed.minX - opened.minX) <= 0.5, "the list opened at x \(opened.minX) and moved to \(typed.minX)")
    }

    /// The autocomplete panel sits 6 pt above the composer's glass and shows its rows on the panel: the list fills the
    /// panel edge to edge (Slack's rows have no padding above or below), both 32 pt suggestions are in view and each
    /// row's title starts 16 pt in, where a row without a picture starts it.
    @Test func autocompletePanelShowsItsRowsOnThePanel() async throws {
        let fixture = ComposerControllerFixture(suggestions: ListSuggestions(names: ["Alice", "Alfred", "Bob"]))
        let window = Self.window()
        fixture.controller.window = window
        let surface = ComposerSurfaceTests.surface(fixture)
        window.contentView?.addSubview(surface)
        ComposerSurfaceTests.lay(surface)
        let glass = try #require(surface.composerFrameOnScreen())

        fixture.type("@al")
        await fixture.controller.autocompleteSettled()
        let panel = fixture.controller.autocompletePanel
        let content = try #require(panel.contentView)
        let list = try #require(content.subviews.compactMap { $0 as? NSScrollView }.first)
        let table = try #require(list.documentView as? NSTableView)
        let visible = list.contentView.documentVisibleRect
        let cell = table.view(atColumn: 0, row: try checkedRow(0, of: table.numberOfRows, "the table"), makeIfNecessary: true)
        cell?.layoutSubtreeIfNeeded()
        let title = (cell as? SuggestionCell)?.label
        window.close()

        #expect(panel.frame.minX >= glass.minX && panel.frame.maxX <= glass.maxX)
        let height = 2 * 32 + 2 * ComposerCompletionPlacement.padding
        #expect(panel.frame.size == CGSize(width: ComposerCompletionPlacement.width, height: height))
        #expect(content.bounds.size == CGSize(width: ComposerCompletionPlacement.width, height: height))
        #expect(list.frame == CGRect(x: 0, y: 0, width: ComposerCompletionPlacement.width, height: height))
        #expect(table.numberOfRows == 2)
        #expect(visible.contains(table.rect(ofRow: 0)) && visible.contains(table.rect(ofRow: 1)))
        #expect(table.tableColumns.first.map { $0.width >= 300 } == true)
        #expect(title?.stringValue == "Alice")
        #expect(title?.frame.minX == SuggestionCell.inset)
    }

    /// A reply started before the transcript shows its original waits, then names it as soon as the host says the
    /// transcript changed, with no keystroke in between.
    @Test func replyRowFollowsTheTranscript() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let shown = TranscriptBox()
        surface.replyPreview = { event in shown.previews[event] ?? .waiting }
        let event = try EventId("$late")
        let arrived = ComposerReplyPreview(sender: UserText("Ava Chen"), quote: "Can we settle the rail order?")

        fixture.controller.beginReply(to: event, thread: .main)
        let waiting = surface.replyRow.preview
        shown.previews[event] = arrived
        surface.replyPreviewMayHaveChanged()

        #expect(waiting == .waiting)
        #expect(surface.replyRow.preview == arrived)
        #expect(surface.replyRow.content.accessibilityLabel()?.contains("Can we settle the rail order?") == true)
    }

    /// A reply row that named its original keeps it once the transcript's window no longer holds the message (a reply
    /// started from a search result followed by the jump to the latest, or scrolling far back): the host's waiting
    /// answer and the keystrokes after it leave the sender and the quote in place.
    @Test func replyRowKeepsTheOriginalItNamed() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let shown = TranscriptBox()
        surface.replyPreview = { event in shown.previews[event] ?? .waiting }
        let event = try EventId("$far")
        let named = ComposerReplyPreview(sender: UserText("Ava Chen"), quote: "Can we settle the rail order?")
        shown.previews[event] = named
        fixture.controller.beginReply(to: event, thread: .main)
        let before = surface.replyRow.preview

        shown.previews[event] = nil
        surface.replyPreviewMayHaveChanged()
        let afterWindowMoved = surface.replyRow.preview
        fixture.type("ok")

        #expect(before == named)
        #expect(afterWindowMoved == named)
        #expect(surface.replyRow.preview == named)
    }

    /// Reply in Thread from the conversation's composer (whose timeline is the main one) names where Return sends: the
    /// placeholder reads "Reply…" and the reply row reads "Replying in thread to Ava Chen" over the thread's first
    /// message; the row's ✕ ends the thread, back to a new message in the conversation, and keeps the text.
    @Test func replyInThreadFromTheConversationNamesTheThread() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, formatting: false)
        let root = try EventId("$root")
        let ava = UserText("Ava Chen")
        surface.replyPreview = { event in event == root ? ComposerReplyPreview(sender: ava, quote: "Can we settle the rail order?") : .waiting }

        let began = fixture.controller.beginThread(root: root, rooting: .mayRoot)
        ComposerSurfaceTests.lay(surface)
        let threading = (
            mode: fixture.controller.model.mode, lead: surface.placeholder.lead, rows: surface.fillRows, inThread: surface.replyRow.inThread,
            shown: !surface.replyRow.isHidden, label: surface.replyRow.content.accessibilityLabel() ?? ""
        )
        fixture.type("kept")
        surface.replyRow.close.performClick(nil)
        ComposerSurfaceTests.lay(surface)

        #expect(began)
        #expect(threading.mode == .thread(root: root))
        #expect(threading.lead == L10n.composerPlaceholderReply())
        #expect(threading.rows == [.reply])
        #expect(threading.inThread && threading.shown)
        #expect(threading.label == L10n.composerReplyingInThread(name: ava) + ": Can we settle the rail order?")
        #expect(fixture.controller.model.mode == .new)
        #expect(surface.fillRows.isEmpty)
        #expect(surface.replyRow.isHidden)
        #expect(fixture.controller.textView.string == "kept")
    }

    /// A video chip shows the video glyph at once (never a blank square), then its first frame with its length bottom
    /// leading once both are read, as Slack's clip chip does (`composer/059`: a play glyph and "1:32"); a video whose frame
    /// can't be read keeps its glyph and shows no length. Photos and videos are both visual, only videos are videos.
    @Test func videoChipShowsItsGlyphThenItsFrameWithItsLength() async throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let frame = try #require(Self.frameImage())
        let readable = URL(fileURLWithPath: "/Volumes/Design/clip.mov")
        surface.thumbnail = { attachment in attachment == .file(readable) ? frame : nil }
        surface.videoLength = { url in url == readable ? 92 : nil }

        fixture.controller.attach([.file(readable), .file(URL(fileURLWithPath: "/Volumes/Design/broken.mp4"))])
        let chips = surface.chips
        let before = chips.map { (glyph: $0.showsGlyph, thumbnail: $0.thumbnail == nil, length: $0.showsLength) }
        await surface.thumbnailsSettled()
        chips.forEach { $0.layoutSubtreeIfNeeded() }

        #expect(chips.count == 2)
        #expect(chips.allSatisfy { $0.content.isVideo && $0.content.isVisual })
        #expect(before.allSatisfy { $0.glyph && $0.thumbnail && !$0.length })
        #expect(!chips[0].showsGlyph && chips[0].thumbnail != nil && chips[0].showsLength && chips[0].length.stringValue == "1:32")
        #expect(chips[0].lengthBadge.frame.minX == 4 && chips[0].lengthBadge.frame.maxY == chips[0].bounds.height - 4)
        #expect(chips[1].showsGlyph && chips[1].thumbnail == nil && !chips[1].showsLength)
        #expect(ComposerChipView.lengthText(5) == "0:05" && ComposerChipView.lengthText(3725) == "1:02:05")
        #expect(ComposerChipContent.isVideo(URL(fileURLWithPath: "/Volumes/Design/shot.png")) == false)
        #expect(ComposerChipContent.isVisual(URL(fileURLWithPath: "/Volumes/Design/shot.png")))
    }

    /// The placeholder hides as soon as an input method marks text in the empty composer, before anything is committed,
    /// and comes back when the composition is cancelled.
    @Test func placeholderHidesUnderMarkedText() {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let view = fixture.controller.textView
        let emptyShows = !surface.placeholderField.isHidden

        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        let composing = surface.placeholderField.isHidden
        ComposerSurfaceTests.lay(surface)
        let composingAfterLayout = surface.placeholderField.isHidden
        view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))

        #expect(emptyShows)
        #expect(composing)
        #expect(composingAfterLayout)
        #expect(!surface.placeholderField.isHidden)
    }

    /// An empty box that holds a block hides its placeholder at once and through a layout pass, and shows it again once
    /// Backspace takes the block away. Mistake: the placeholder decided by the text being empty alone.
    @Test(arguments: [ComposerFormat.quote, .bulletedList, .numberedList, .codeBlock])
    func placeholderHidesUnderAnEmptyBlock(_ format: ComposerFormat) {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let view = fixture.controller.textView

        view.applyFormat(format, sender: nil)
        let hiddenAtOnce = surface.placeholderField.isHidden
        ComposerSurfaceTests.lay(surface)
        let hiddenAfterLayout = surface.placeholderField.isHidden
        view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        let shownAgain = !surface.placeholderField.isHidden

        #expect(hiddenAtOnce)
        #expect(hiddenAfterLayout)
        #expect(shownAgain)
    }

    /// The notice row goes as soon as the text it refers to is edited.
    @Test func noticeRowGoesWhenTheTextIsEdited() async {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, formatting: false)
        fixture.type("/invite nobody")
        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        ComposerSurfaceTests.lay(surface)
        let shown = (notice: fixture.controller.notice, rows: surface.fillRows, hidden: surface.noticeRow.isHidden)

        fixture.type("x")
        ComposerSurfaceTests.lay(surface)

        #expect(shown.notice == .invalidCommand("invite"))
        #expect(shown.rows == [.notice(lines: 1)])
        #expect(!shown.hidden)
        #expect(fixture.controller.notice == nil)
        #expect(surface.fillRows.isEmpty)
        #expect(surface.noticeRow.isHidden)
    }

    /// Each formatting cell does what its Format menu item does to the selection (Add Link… asks for the address), and
    /// the format it applied shows its cell bright, alone. Divider adds a line rather than turning a format on.
    @Test(arguments: ComposerFormat.allCases.filter { $0 != .divider })
    func formattingCellDoesWhatItsMenuItemDoes(format: ComposerFormat) throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        surface.setFormattingShown(true)
        fixture.type("word")
        let view = fixture.controller.textView
        view.setSelectedRange(NSRange(location: 0, length: 4))
        let index = try #require(ComposerFormattingRow.items.firstIndex(of: format))

        surface.formattingRow.cells[index].performClick(nil)
        let pressed = surface.formattingRow.cells.indices.filter { surface.formattingRow.cells[$0].tint == .iconButtonGlyphHover }

        if format == .link {
            #expect(fixture.prompts.asked == ["link:word"])
            #expect(view.formatsCoveringSelection().isEmpty)
            #expect(pressed.isEmpty)
        } else {
            #expect(view.formatsCoveringSelection() == [format])
            #expect(pressed == [index])
            #expect(surface.formattingRow.active == [format])
        }
    }

    /// The formatting bar's symbols grey while the text field lacks the focus, as Slack greys its bar, and an applied
    /// format's symbol stays bright, its plate shown only with the focus.
    @Test func formattingRowDimsWithoutTheFocus() throws {
        let fixture = ComposerControllerFixture()
        let window = Self.window()
        fixture.controller.window = window
        let surface = ComposerSurfaceTests.surface(fixture)
        window.contentView?.addSubview(surface)
        surface.setFormattingShown(true)
        fixture.type("word")
        fixture.controller.textView.setSelectedRange(NSRange(location: 0, length: 4))
        fixture.controller.textView.toggleComposerBold(nil)

        window.makeFirstResponder(fixture.controller.textView)
        let focused = surface.formattingRow.cells.map(\.tint)
        let pressedFocused = try checked(0, of: surface.formattingRow.cells, "the formatting row").isOn
        window.makeFirstResponder(nil)
        let unfocused = surface.formattingRow.cells.map(\.tint)
        window.close()

        #expect(focused == [.iconButtonGlyphHover] + Array(repeating: ColourRole.composerFormatGlyph, count: ComposerFormattingRow.items.count - 1))
        #expect(unfocused == [.iconButtonGlyphHover] + Array(repeating: ColourRole.composerFormatQuietGlyph, count: ComposerFormattingRow.items.count - 1))
        #expect(pressedFocused)
        #expect(try !checked(0, of: surface.formattingRow.cells, "the formatting row").isOn)
    }

    /// The Add menu has Photos… (photos and videos) and Files…, whose chosen files become chips; a guest's Add menu
    /// opens no panel and the host explains why, as it does for files handed to the composer directly.
    @Test func addMenuChoosesPhotosOrFilesAndRefusesAGuest() {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        surface.thumbnail = { _ in nil }
        let chooser = ChooserRecord()
        let photo = URL(fileURLWithPath: "/Volumes/Design/shot.png")
        let file = URL(fileURLWithPath: "/Volumes/Design/spec.pdf")
        surface.choose = { visual, _, chosen in
            chooser.asked.append(visual)
            chosen(visual ? [photo] : [file])
        }
        let guest = ComposerControllerFixture(capabilities: LiveCapabilities(AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded))))
        let guestSurface = ComposerSurfaceTests.surface(guest)
        let guestChooser = ChooserRecord()
        guestSurface.choose = { visual, _, _ in guestChooser.asked.append(visual) }

        let menu = surface.addMenu()
        menu.performActionForItem(at: menu.indexOfItem(withTitle: L10n.composerAddPhotos()))
        menu.performActionForItem(at: menu.indexOfItem(withTitle: L10n.composerAddFromComputer()))
        let guestMenu = guestSurface.addMenu()
        guestMenu.performActionForItem(at: guestMenu.indexOfItem(withTitle: L10n.composerAddFromComputer()))
        guest.controller.attach([.file(photo)])

        #expect(chooser.asked == [true, false])
        #expect(fixture.controller.attachments == [.file(photo), .file(file)])
        #expect(surface.chips.map(\.content.name) == ["shot.png", "spec.pdf"])
        #expect(guestChooser.asked.isEmpty)
        #expect(guest.controller.attachments.isEmpty)
        #expect(guest.host.requests == ["needsFullAccount", "needsFullAccount"])
    }

    /// The + carries the Add menu as its own menu, filled as AppKit opens it, so a right click and the acceptance
    /// driver's in-app backend (which reads a menu a control carries, never one an action pops up) find the same items
    /// as the click: Location among them once the host sends locations, and choosing it asks the host for one position.
    @Test func plusCarriesTheAddMenuWithLocation() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let bare = ComposerSurfaceTests.surface(ComposerControllerFixture())
        var asked = 0
        surface.shareLocation = { _ in asked += 1 }

        let menu = try #require(surface.plusButton.menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        let titles = menu.items.map(\.title)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: L10n.composerAddLocation()))
        menu.delegate?.menuNeedsUpdate?(menu)
        let bareMenu = try #require(bare.plusButton.menu)
        bareMenu.delegate?.menuNeedsUpdate?(bareMenu)

        #expect(titles == surface.addMenu().items.map(\.title))
        #expect(menu.items.map(\.title) == titles)
        #expect(asked == 1)
        #expect(bareMenu.item(withTitle: L10n.composerAddLocation()) == nil)
    }

    /// Photos… and Files… run their panel as a sheet on a window, never as a panel of its own, which AppKit would
    /// centre on the main display: on the window the surface is in while the host has given the composer none, and on
    /// the composer's window once it has. The surface's window is found among the app's windows.
    @Test func addMenuPanelIsASheetOnTheComposersWindowOrTheSurfaces() {
        _ = NSApplication.shared
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let window = Self.window()
        window.contentView?.addSubview(surface)
        let composerWindow = Self.window()
        var parents: [NSWindow?] = []
        surface.choose = { _, parent, chosen in
            parents.append(parent)
            chosen([])
        }

        let menu = surface.addMenu()
        menu.performActionForItem(at: menu.indexOfItem(withTitle: L10n.composerAddPhotos()))
        fixture.controller.window = composerWindow
        menu.performActionForItem(at: menu.indexOfItem(withTitle: L10n.composerAddFromComputer()))

        #expect(parents.count == 2)
        #expect(parents.first.flatMap { $0 } === window)
        #expect(parents.last.flatMap { $0 } === composerWindow)
    }

    /// A chip's remove button removes its own attachment and leaves the others in order.
    @Test func chipRemoveTakesItsOwnAttachment() {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        surface.thumbnail = { _ in nil }
        let files = ["a.pdf", "b.pdf", "c.pdf"].map { URL(fileURLWithPath: "/Volumes/Design/\($0)") }
        fixture.controller.attach(files.map { .file($0) })

        surface.chips[1].remove.performClick(nil)

        #expect(fixture.controller.attachments == [.file(files[0]), .file(files[2])])
        #expect(surface.chips.map(\.content.name) == ["a.pdf", "c.pdf"])
    }

    /// Mention types "@" at the caret, with a space before it after a word; Commands types "/" in an empty box once, and
    /// its menu item is disabled while the box holds text.
    @Test func mentionAndCommandsTypeTheirTriggers() {
        let empty = ComposerControllerFixture()
        let emptySurface = ComposerSurfaceTests.surface(empty)
        let word = ComposerControllerFixture()
        let wordSurface = ComposerSurfaceTests.surface(word)
        word.type("hi")
        let spaced = ComposerControllerFixture()
        let spacedSurface = ComposerSurfaceTests.surface(spaced)
        spaced.type("hi ")
        let command = ComposerControllerFixture()
        let commandSurface = ComposerSurfaceTests.surface(command)
        let texted = ComposerControllerFixture()
        let textedSurface = ComposerSurfaceTests.surface(texted)
        let emptyCommands = commandSurface.moreToolsMenu()
        texted.type("hello")
        let textCommands = textedSurface.moreToolsMenu()

        emptySurface.moreToolsMenu().performActionForItem(at: 1)
        wordSurface.mentionButton.performClick(nil)
        spacedSurface.moreToolsMenu().performActionForItem(at: 1)
        emptyCommands.performActionForItem(at: 0)
        commandSurface.moreToolsMenu().performActionForItem(at: 0)
        textCommands.performActionForItem(at: 0)

        #expect(empty.controller.textView.string == "@")
        #expect(word.controller.textView.string == "hi @")
        #expect(spaced.controller.textView.string == "hi @")
        #expect(command.controller.textView.string == "/")
        #expect(emptyCommands.items.first?.isEnabled == true)
        #expect(textCommands.items.first?.isEnabled == false)
        #expect(texted.controller.textView.string == "hello")
    }

    /// Send loses its tint and the Return hint goes while the window is not key, and both come back when it is key
    /// again; the text stays.
    @Test func sendLosesItsTintWhileTheWindowIsNotKey() {
        let fixture = ComposerControllerFixture()
        let window = Self.window()
        fixture.controller.window = window
        let surface = ComposerSurfaceTests.surface(fixture)
        window.contentView?.addSubview(surface)
        #expect(window.makeFirstResponder(fixture.controller.textView))
        fixture.type("hello")
        ComposerSurfaceTests.lay(surface)
        let key = (tinted: surface.sendButton.isTinted, hint: !surface.returnHint.isHidden)

        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        ComposerSurfaceTests.lay(surface)
        let resigned = (tinted: surface.sendButton.isTinted, hint: !surface.returnHint.isHidden)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        ComposerSurfaceTests.lay(surface)
        window.close()

        #expect(key.tinted && key.hint)
        #expect(!resigned.tinted && !resigned.hint)
        #expect(surface.sendButton.isTinted && !surface.returnHint.isHidden)
        #expect(fixture.controller.textView.string == "hello")
    }

    /// A 4 x 4 grey image standing for a video's first frame.
    static func frameImage() -> CGImage? {
        let image = NSImage(size: CGSize(width: 4, height: 4), flipped: false) { rect in
            NSColor.gray.setFill()
            rect.fill()
            return true
        }
        return image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.cgImage
    }
}

/// The reply row's preview of the message replied to, from the card's transcript (DESIGN.md 3.11.8).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ComposerReplyPreviewTests {
    /// A message, a photo, a location, a poll and a message not decrypted yet from Alice in `room`.
    static func transcript(in room: RoomId) -> [ListsMessage] {
        [
            ListsMessage("$text", in: room, body: "Can we settle the rail order?\\nThen ship.", at: 1_700_000_100_000),
            ListsMessage(
                "$photo", in: room, from: ListsStore.alice, type: "m.room.message",
                content: #"{"msgtype":"m.image","body":"shot.png","url":"mxc://example.org/shot"}"#, at: 1_700_000_101_000),
            ListsMessage(
                "$where", in: room, from: ListsStore.alice, type: "m.room.message",
                content: #"{"msgtype":"m.location","body":"Office","geo_uri":"geo:51.5,-0.12"}"#, at: 1_700_000_102_000),
            ListsMessage(
                "$poll", in: room, from: ListsStore.alice, type: "m.poll.start",
                content: #"{"m.text":"Where?","m.poll":{"kind":"m.disclosed","max_selections":1,"question":{"m.text":"Where?"},"answers":[{"m.id":"a","m.text":"Park"}]}}"#,
                at: 1_700_000_103_000),
            ListsMessage(
                "$sealed", in: room, from: ListsStore.alice, type: "m.room.encrypted",
                content: #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AwgAEnAcipher","session_id":"never-shared","sender_key":"c2VuZGVya2V5","device_id":"ALICEDEV"}"#,
                at: 1_700_000_104_000),
        ]
    }

    /// The reply row's preview of every row Reply is offered on: a message's first line, "Photo", "Location", the poll's
    /// question, the transcript's words for a message it can't read yet, each with its sender; a message the transcript
    /// doesn't show waits.
    @Test func replyPreviewNamesEveryKindOfOriginal() async throws {
        let room = try RoomId("!replies:example.org")
        let store = try await ListsStore.make()
        try await store.join(room, name: "Replies", members: [ListsStore.alice])
        try await store.sync(Self.transcript(in: room))
        let window = TimelineWindow(store: store)
        _ = await window.show(room)
        let items = window.timeline.displayed

        let previews = try ["$text", "$photo", "$where", "$poll", "$sealed", "$missing"].map { ComposerReplyPreview.of(try EventId($0), in: items) }
        window.close()
        await store.release()

        let sender = previews[0].sender
        #expect(sender != nil)
        #expect(previews[0] == ComposerReplyPreview(sender: sender, quote: "Can we settle the rail order? Then ship."))
        #expect(previews[1] == ComposerReplyPreview(sender: sender, quote: L10n.composerReplyPhoto()))
        #expect(previews[2] == ComposerReplyPreview(sender: sender, quote: L10n.previewLocation()))
        #expect(previews[3] == ComposerReplyPreview(sender: sender, quote: L10n.previewPoll(question: UserText("Where?"))))
        #expect(previews[4].sender == sender)
        #expect([L10n.timelineAwaitingDecryption(), L10n.timelineUnableToDecrypt()].contains(previews[4].quote))
        #expect(previews[5] == .waiting)
    }
}

/// The reply row's quote of formatted originals, from the card's transcript (DESIGN.md 3.11.8).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ComposerReplyQuoteTests {
    /// A spoiler, a code block, a quote followed by a paragraph, and a list from Alice in `room`.
    static func transcript(in room: RoomId) -> [ListsMessage] {
        [
            Self.formatted("$spoiler", in: room, body: "The answer is forty-two", html: "The answer is <span data-mx-spoiler>forty-two</span>", at: 1),
            Self.formatted(
                "$code", in: room, body: "```swift\\nlet x = 1\\nlet y = 2\\n```", html: "<pre><code>let x = 1\\nlet y = 2\\n</code></pre>", at: 2),
            Self.formatted("$quote", in: room, body: "> Ship it\\n\\nAgreed", html: "<blockquote><p>Ship it</p></blockquote><p>Agreed</p>", at: 3),
            Self.formatted("$list", in: room, body: "- One\\n- Two", html: "<ul><li>One</li><li>Two</li></ul>", at: 4),
        ]
    }

    /// An HTML message `id` from Alice in `room` with `body` and `html`, `offset` seconds into the transcript.
    static func formatted(_ id: String, in room: RoomId, body: String, html: String, at offset: Int64) -> ListsMessage {
        ListsMessage(
            id, in: room, from: ListsStore.alice, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"\#(body)","format":"org.matrix.custom.html","formatted_body":"\#(html)"}"#,
            at: 1_700_000_100_000 + offset * 1_000)
    }

    /// The quote keeps a spoiler hidden, as the transcript does, behind the word the conversation list's preview uses,
    /// and writes no Markdown: a code block quotes its code without the fence, a quote its words without "> ", a list
    /// its items without "- ".
    @Test func replyQuoteHidesSpoilersAndWritesNoMarkup() async throws {
        let room = try RoomId("!quotes:example.org")
        let store = try await ListsStore.make()
        try await store.join(room, name: "Quotes", members: [ListsStore.alice])
        try await store.sync(Self.transcript(in: room))
        let window = TimelineWindow(store: store)
        _ = await window.show(room)
        let items = window.timeline.displayed

        let quotes = try ["$spoiler", "$code", "$quote", "$list"].map { ComposerReplyPreview.of(try EventId($0), in: items).quote }
        window.close()
        await store.release()

        #expect(quotes == ["The answer is \(L10n.a11ySpoiler())", "let x = 1 let y = 2", "Ship it Agreed", "One Two"])
        #expect(!quotes[0].contains("forty-two"))
    }
}

/// What the composer's upload row says of the card's own uploads (DESIGN.md 3.11.8).
struct ComposerUploadsTests {
    /// The echo of an own upload of `name` with `done` of `total` bytes sent, or queued when `done` is `nil`.
    static func echo(_ transaction: String, _ name: String, done: Int64?, total: Int64) throws -> TimelineItem {
        let id = try TransactionId(transaction)
        let phase: OutgoingPhase = done.map { .uploading(done: $0, total: total) } ?? .queued
        let echo = OutgoingEchoItem(transaction: id, kind: .media, body: UserText(name), phase: phase, queue: .waiting)
        return TimelineItem(id: .item(.outgoing(id)), content: .outgoing(echo))
    }

    /// One upload is named with its share; three read "Uploading 3 files" with the share of all their bytes; queued
    /// echoes and other rows count for nothing, and with no upload running there is no pill.
    @Test func uploadPillNamesOneFileOrCountsSeveralWithTheirCombinedShare() throws {
        let one = [try Self.echo("t1", "design.pdf", done: 40, total: 100)]
        let three = [
            try Self.echo("t1", "design.pdf", done: 40, total: 100), try Self.echo("t2", "shot.png", done: 100, total: 100),
            try Self.echo("t3", "clip.mov", done: 0, total: 200), try Self.echo("t4", "later.pdf", done: nil, total: 300),
        ]
        let idle = [try Self.echo("t4", "later.pdf", done: nil, total: 300)]

        let single = ComposerUploads(items: one)
        let several = ComposerUploads(items: three)
        let none = ComposerUploads(items: idle)

        #expect(single?.label == L10n.composerUploadingOne(name: "design.pdf"))
        #expect(single?.percentage == "40%")
        #expect(several?.label == L10n.composerUploadingMany(count: 3))
        #expect(several?.label.contains("3") == true)
        #expect(several?.fraction == 140.0 / 400.0)
        #expect(several?.percentage == "35%")
        #expect(none == nil)
        #expect(ComposerUploads(items: []) == nil)
    }
}

/// What the transcript shows of each message, as a test sets it.
@MainActor
final class TranscriptBox {
    var previews: [EventId: ComposerReplyPreview] = [:]
}

/// What the file chooser was asked for.
@MainActor
final class ChooserRecord {
    /// Whether each request was for photos and videos.
    var asked: [Bool] = []

    @Test func emptyCodeBoxReservesItsPaddingBeforeTyping() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let view = fixture.controller.textView
        view.toggleComposerCodeBlock(nil)
        ComposerSurfaceTests.lay(surface)
        let clip = try #require(view.enclosingScrollView?.contentView)
        let height = clip.bounds.height
        fixture.type("x")
        ComposerSurfaceTests.lay(surface)
        #expect(clip.bounds.height == height)
    }
}
