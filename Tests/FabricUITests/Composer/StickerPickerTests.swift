import AppKit
import FabricAPI
import FabricComponents
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestViews
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// The sticker picker and the Add menu's Stickers (DESIGN.md C57): Stickers sits between Photos… and Files… where the
/// host sends stickers and the account may send them; the picker shows Recents and one tab per pack, each named for
/// VoiceOver, every sticker a button named by its body; a click or Return chooses, while hovering, moving the selection,
/// searching and switching tabs choose nothing, and the click that only brings Fabric forward is refused. With no pack
/// the grid's place says so; an encrypted conversation adds the line saying pack images are not encrypted, a disclosure
/// that grows the picker.
@MainActor
@Suite(.scratchDirectory)
struct StickerPickerTests {
    nonisolated static let design = try! RoomId("!design:fabric.test")

    /// Two packs: "Party" (a declared name, stickers and emoji) and one named by its room, stickers only.
    static func packs() -> [ImagePack] {
        let party = ImagePack(
            id: ImagePackID(room: design, stateKey: "party"), source: .thisRoom, name: .declared(UserText("Party")),
            attribution: UserText("Drawn by Ava"), avatar: nil, usage: nil,
            images: [
                ImagePackImage(shortcode: "wave", url: try! MxcUri("mxc://fabric.test/wave"), body: "Waving hand"),
                ImagePackImage(shortcode: "cat_dance", url: try! MxcUri("mxc://fabric.test/cat")),
            ], roomName: .named(UserText("Design Review")))
        let room = ImagePack(
            id: ImagePackID(room: design, stateKey: "plain"), source: .thisRoom, name: .room(.named(UserText("Design Review"))), attribution: nil,
            avatar: nil, usage: [.sticker],
            images: [ImagePackImage(shortcode: "thumbs", url: try! MxcUri("mxc://fabric.test/thumbs"), body: "Thumbs up")],
            roomName: .named(UserText("Design Review")))
        return [party, room]
    }

    /// `text` without the isolation marks the strings put around each argument.
    static func plain(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }

    /// A picker of the two packs with `recents`, encrypted or not, off screen.
    static func picker(encrypted: Bool = false, recents: [StickerChoice] = [], packs: [ImagePack] = packs(), recorder: SurfaceRecorder = SurfaceRecorder())
        -> (StickerPickerController, RecordingInlineImages)
    {
        let images = RecordingInlineImages(delivering: nil)
        let content = StickerPickerContent(shelf: StickerShelf(available: packs), recents: recents, encrypted: encrypted, locale: Locale(identifier: "en_US"))
        let picker = StickerPickerController(content: content, images: images, presentation: .offscreen(recorder))
        picker.loadViewIfNeeded()
        return (picker, images)
    }

    /// The Add menu holds Stickers between Photos… and Files… once the host sends stickers, and choosing it hands the host
    /// the composer and the + circle; without the host's sender, Stickers is left out.
    @Test func addMenuOffersStickersBetweenPhotosAndFiles() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let bare = ComposerSurfaceTests.surface(ComposerControllerFixture())
        var anchors: [NSView] = []
        surface.chooseSticker = { _, anchor in anchors.append(anchor) }
        surface.shareLocation = { _ in }

        let menu = try #require(surface.plusButton.menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        let titles = menu.items.map(\.title)
        menu.performActionForItem(at: 1)
        let bareTitles = bare.addMenu().items.map(\.title)

        #expect(titles == [L10n.composerAddPhotos(), L10n.composerAddStickers(), L10n.composerAddFromComputer(), L10n.composerAddLocation()])
        #expect(anchors.count == 1)
        #expect(anchors.first === surface.plusButton)
        #expect(bareTitles == [L10n.composerAddPhotos(), L10n.composerAddFromComputer()])
    }

    /// A guest on a server before v1.2 may send no `m.sticker` (`guest_access.md`), so its Add menu has no Stickers; on
    /// v1.2 it has.
    @Test func guestSeesStickersOnlyFromVersionOnePointTwo() {
        func titles(_ versions: [String]) -> [String] {
            let fixture = ComposerControllerFixture(
                capabilities: LiveCapabilities(AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: versions)))))
            let surface = ComposerSurfaceTests.surface(fixture)
            surface.chooseSticker = { _, _ in }
            return surface.addMenu().items.map(\.title)
        }

        let old = titles(["v1.1"])
        let new = titles(["v1.2"])

        #expect(!old.contains(L10n.composerAddStickers()))
        #expect(new.contains(L10n.composerAddStickers()))
    }

    /// Recents and each pack are tabs named for VoiceOver; the grid of a pack is named by the pack, each sticker by its
    /// body, else its shortcode, and the header names the pack's room and counts its images by usage.
    @Test func tabsStickersAndHeaderAreNamed() {
        let (picker, images) = Self.picker()
        let view = picker.pickerView

        view.show(.pack(0))
        let party = view.grid.cells.map { $0.accessibilityLabel() ?? "" }
        let partyHeader = (view.headerName.stringValue, view.headerSource.stringValue, view.headerSource.toolTip)
        view.show(.pack(1))
        let plainHeader = (view.headerName.stringValue, view.headerSource.stringValue)

        #expect(view.tabs.map { $0.accessibilityLabel() ?? "" } == ["Recents", "Party", "Design Review"])
        #expect(party == ["Waving hand", "cat_dance"])
        #expect(view.grid.cells.map(\.toolTip) == ["Thumbs up"])
        #expect(view.grid.accessibilityLabel() == "Design Review")
        #expect(partyHeader.0 == "Party")
        #expect(Self.plain(partyHeader.1) == "From Design Review · 2 stickers, 2 emoji")
        #expect(partyHeader.2 == "Drawn by Ava")
        #expect(Self.plain(plainHeader.1) == "From Design Review · 1 sticker")
        #expect(images.subscribed.map(\.source.rawValue).contains("mxc://fabric.test/thumbs"))
    }

    /// A click on a sticker closes the picker and hands the sticker on, once; hovering shows its body in the footer and
    /// chooses nothing; the click that only brings Fabric forward is refused.
    @Test func clickChoosesAndHoverOnlyPreviews() throws {
        let recorder = SurfaceRecorder()
        let (picker, _) = Self.picker(recorder: recorder)
        var chosen: [String] = []
        var visibleWhenChosen: [Bool] = []
        let preview = try RoomListAvatarTests.image()
        var delivered: CGImage?
        picker.onChoose = { sticker, image in
            delivered = image
            chosen.append(sticker.image.shortcode)
            visibleWhenChosen.append(recorder.isVisible(.stickerPicker))
        }
        picker.show(from: NSView())
        let cell = try #require(picker.pickerView.grid.cells.first)
        cell.picture.image = preview
        let grid = picker.pickerView.grid
        let centre = cell.convert(CGPoint(x: cell.bounds.midX, y: cell.bounds.midY), to: nil)
        grid.hover.pointerSource = { centre }
        grid.updateTrackingAreas()

        grid.hover.recompute(.move)
        let footer = picker.pickerView.footerBody.stringValue
        let afterHover = chosen
        let shownBeforeClick = recorder.isVisible(.stickerPicker)
        cell.performClick(nil)

        #expect(footer == "Waving hand")
        #expect(afterHover.isEmpty)
        #expect(shownBeforeClick)
        #expect(chosen == ["wave"] && delivered === preview)
        #expect(visibleWhenChosen == [false])
        #expect(!picker.isShown)
        #expect(!cell.acceptsFirstMouse(for: nil))
    }

    /// Stationary hover scrolls to the right face without stealing the keyboard's preview; a real pointer move then makes
    /// the sticker under it the choice, so the footer, the outline and Return agree (ledger B-45).
    @Test func keyboardScrollKeepsStickerPreviewUntilPointerMoves() throws {
        let pack = ImagePackID(room: Self.design, stateKey: "sticker-grid")
        let stickers = try (0..<40).map { index in
            StickerChoice(pack: pack, image: ImagePackImage(shortcode: "sticker-\(index)", url: try MxcUri("mxc://example.org/sticker-\(index)")))
        }
        let (picker, _) = Self.picker(recents: stickers)
        picker.show(from: NSView())
        let view = picker.pickerView
        let grid = view.grid
        let scroll = try #require(grid.enclosingScrollView)
        let clip = scroll.contentView
        view.layoutSubtreeIfNeeded()
        let first = try #require(grid.cells.first)
        var point = first.convert(CGPoint(x: first.bounds.midX, y: first.bounds.midY), to: nil)
        grid.hover.pointerSource = { point }
        grid.updateTrackingAreas()

        grid.hover.recompute(.move)
        grid.moveSelection(by: 0)
        grid.moveSelection(by: 20)
        let previous = grid.hover.current
        let origin = clip.bounds.origin
        let row = StickerGridView.cell
        // Scroll a row further down so the keyboard choice moves up but stays visible.
        clip.setBoundsOrigin(CGPoint(x: origin.x, y: origin.y + row))
        grid.viewportDidScroll()
        let keyboard = try #require(grid.selectedSticker)
        let footerWhileStill = view.footerBody.stringValue
        let index = try #require(grid.hover.current)
        let underPointer = try #require(stickers.indices.contains(index) ? stickers[index] : nil)
        point.x += 1
        grid.hover.recompute(.move)

        #expect(index != previous && underPointer != keyboard && footerWhileStill == keyboard.label)
        #expect(grid.selectedSticker == underPointer && view.footerBody.stringValue == underPointer.label)
        #expect(grid.cells.indices.filter { grid.cells[$0].isSelected } == [index], "the outline is not on the sticker the footer names")

        // A keyboard selection scrolled away entirely must cease being Return's target.
        grid.moveSelection(by: stickers.count)
        let last = try #require(grid.cells.last)
        #expect(grid.selectedSticker == last.sticker)
        clip.setBoundsOrigin(.zero)
        grid.viewportDidScroll()
        #expect(!clip.documentVisibleRect.intersects(last.frame))
        #expect(grid.selectedSticker == nil && view.footerBody.stringValue.isEmpty)
    }

    /// The keyboard: arrows move the selection and send nothing; Return chooses the selected sticker; Escape closes and
    /// chooses nothing.
    @Test func arrowsSelectAndReturnChooses() throws {
        let (picker, _) = Self.picker()
        var chosen: [String] = []
        picker.onChoose = { choice, _ in chosen.append(choice.image.shortcode) }
        picker.show(from: NSView())
        let grid = picker.pickerView.grid
        func key(_ code: UInt16) throws -> NSEvent {
            try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: code))
        }

        grid.keyDown(with: try key(124))
        grid.keyDown(with: try key(124))
        let afterArrows = chosen
        let selected = grid.selectedSticker?.image.shortcode
        grid.keyDown(with: try key(36))

        #expect(afterArrows.isEmpty)
        #expect(selected == "cat_dance")
        #expect(chosen == ["cat_dance"])
    }

    /// Escape on the grid closes the picker without choosing.
    @Test func escapeClosesWithoutChoosing() throws {
        let recorder = SurfaceRecorder()
        let (picker, images) = Self.picker(recorder: recorder)
        var chosen = 0
        var closed = 0
        picker.onChoose = { _, _ in chosen += 1 }
        picker.onClose = { closed += 1 }
        picker.show(from: NSView())
        let escape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))

        picker.pickerView.grid.moveSelection(by: 0)
        picker.pickerView.grid.keyDown(with: escape)

        #expect(chosen == 0)
        #expect(closed == 1)
        #expect(!recorder.isVisible(.stickerPicker))
        #expect(images.held == 0)
    }

    /// On screen the picker is a card inside the conversation's window, as the reaction picker is, never a popover (whose
    /// window, in an app that is not the active one, AppKit never put on screen: row B17, 2026-11-18): it lies in the
    /// window's content view inside the pane, holds the keyboard with its stickers named for VoiceOver, and closing it takes
    /// it out of the window and gives the keyboard back to what had it, choosing nothing.
    @Test func onScreenThePickerIsACardInsideTheWindow() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = try #require(window.contentView)
        let pane = NSView(frame: NSRect(x: 260, y: 0, width: 640, height: 700))
        let anchor = NSButton(frame: NSRect(x: 20, y: 20, width: 24, height: 24))
        let field = KeyTakingView(frame: NSRect(x: 60, y: 20, width: 300, height: 24))
        content.addSubview(pane)
        pane.addSubview(anchor)
        pane.addSubview(field)
        window.makeFirstResponder(field)
        let before = window.firstResponder
        let images = RecordingInlineImages(delivering: nil)
        let picker = StickerPickerController(
            content: StickerPickerContent(shelf: StickerShelf(available: Self.packs()), recents: [], encrypted: false, locale: Locale(identifier: "en_US")),
            images: images, presentation: .onScreen)
        var chosen = 0
        var closed = 0
        picker.onChoose = { _, _ in chosen += 1 }
        picker.onClose = { closed += 1 }

        picker.show(from: anchor, within: pane)
        let inWindow = content.subviews.contains { $0 === picker.pickerView }
        let frame = picker.pickerView.frame
        #expect(pane.frame.contains(frame))
        let keyboard = window.firstResponder
        let named = TestViews.descendants(StickerCell.self, of: picker.pickerView).compactMap { $0.accessibilityLabel() }
        picker.pickerView.search.stringValue = "wave"
        picker.pickerView.filter("wave")
        pane.frame = NSRect(x: 180, y: 0, width: 280, height: 380)
        window.setContentSize(NSSize(width: 460, height: 380))
        window.layoutIfNeeded()
        #expect(pane.frame.contains(picker.pickerView.frame))
        #expect(picker.pickerView.search.stringValue == "wave" && picker.pickerView.grid.selectedSticker?.image.shortcode == "wave")
        picker.close()
        let inWindowAfter = content.subviews.contains { $0 === picker.pickerView }
        let keyboardAfter = window.firstResponder

        #expect(inWindow)
        #expect(frame.width == StickerPickerView.width)
        #expect(keyboard === picker.pickerView.grid)
        #expect(!named.isEmpty)
        #expect(!inWindowAfter)
        #expect(before === field)
        #expect(keyboardAfter === field)
        #expect(chosen == 0)
        #expect(closed == 1)
        #expect(images.held == 0)
    }

    /// Searching shows every pack's stickers whose body or shortcode holds the text, and chooses nothing; clearing it
    /// shows the tab again.
    @Test func searchFiltersEveryPackAndSendsNothing() {
        let (picker, _) = Self.picker()
        var chosen = 0
        picker.onChoose = { _, _ in chosen += 1 }
        let view = picker.pickerView

        view.filter("thumbs")
        let found = view.grid.cells.map { $0.accessibilityLabel() ?? "" }
        let header = view.headerName.stringValue
        view.filter("zebra")
        let none = (view.grid.cells.count, view.emptyTitle.stringValue, view.emptyTitle.isHidden)

        #expect(found == ["Thumbs up"])
        #expect(header == "Search Results")
        #expect(none.0 == 0)
        #expect(none.1 == "No stickers match your search")
        #expect(!none.2)
        #expect(chosen == 0)
    }

    @Test func returnInStickerSearchRequiresThePreviewedChoice() throws {
        let (picker, _) = Self.picker()
        var chosen: [String] = []
        picker.onChoose = { choice, _ in chosen.append(choice.label) }
        picker.show(from: NSView())
        let view = picker.pickerView
        let editor = NSTextView()
        let confirm = #selector(NSResponder.insertNewline(_:))
        #expect(picker.control(view.search, textView: editor, doCommandBy: confirm))
        #expect(chosen.isEmpty && picker.isShown)
        let oldButton = try #require(view.grid.cells.first)
        view.search.stringValue = "thumb"
        view.filter("thumb")
        oldButton.performClick(nil)
        #expect(chosen.isEmpty && picker.isShown)
        #expect(view.grid.cells.first?.isSelected == true && view.footerBody.stringValue == "Thumbs up")
        #expect(picker.control(view.search, textView: editor, doCommandBy: confirm))
        #expect(chosen == ["Thumbs up"])
    }

    @Test func stickerSearchAndPackFollowTheirContentAcrossARefresh() {
        let packs = Self.packs()
        let (picker, _) = Self.picker(packs: packs)
        let view = picker.pickerView
        view.search.stringValue = "a"
        view.filter("a")
        view.grid.moveSelection(by: 1)
        let selected = view.grid.selectedSticker
        picker.update(StickerPickerContent(shelf: StickerShelf(available: packs.reversed()), recents: [], encrypted: false, locale: .current))
        #expect(view.activeTab == .pack(1))
        #expect(view.search.stringValue == "a" && view.grid.selectedSticker == selected)
        #expect(view.footerBody.stringValue == selected?.label)
    }

    /// Recents opens first when it holds a sticker; with none, the first pack opens.
    @Test func recentsOpensFirstWhenItHoldsAStickerElseTheFirstPack() {
        let packs = Self.packs()
        let recent = StickerShelf(available: packs).stickers(of: packs[1])

        let withRecents = Self.picker(recents: recent).0.pickerView
        let without = Self.picker().0.pickerView

        #expect(withRecents.activeTab == .recents)
        #expect(withRecents.grid.cells.map { $0.accessibilityLabel() ?? "" } == ["Thumbs up"])
        #expect(without.activeTab == .pack(0))
    }

    /// With no pack offering stickers, the grid's place says so and where packs come from.
    @Test func noPacksSaysWherePacksComeFrom() {
        let emojiOnly = ImagePack(
            id: ImagePackID(room: Self.design, stateKey: "e"), source: .thisRoom, name: .declared(UserText("Emoji")), attribution: nil, avatar: nil,
            usage: [.emoticon], images: [ImagePackImage(shortcode: "smile", url: try! MxcUri("mxc://fabric.test/smile"))])

        let view = Self.picker(packs: [emojiOnly]).0.pickerView

        #expect(view.tabs.count == 1)
        #expect(view.emptyTitle.stringValue == "No Sticker Packs")
        #expect(view.emptyDetail.stringValue == "Packs from this conversation, its space, or that you use in all conversations appear here.")
        #expect(!view.emptyTitle.isHidden)
        #expect(view.grid.cells.isEmpty)
    }

    /// Only an encrypted conversation shows the line saying pack images are not encrypted; it is a disclosure,
    /// "collapsed" until pressed, then "expanded" with the text under it, and the picker grows to hold it.
    @Test func encryptedConversationShowsTheDisclosureLine() {
        let encrypted = Self.picker(encrypted: true).0.pickerView
        let clear = Self.picker(encrypted: false).0.pickerView
        let closedHeight = encrypted.preferredSize.height

        let collapsed = encrypted.encryptionLine.accessibilityValue() as? String
        encrypted.encryptionLine.performClick(nil)
        let expanded = encrypted.encryptionLine.accessibilityValue() as? String

        #expect(encrypted.subviews.contains(encrypted.encryptionLine))
        #expect(!clear.subviews.contains(clear.encryptionLine))
        #expect(encrypted.encryptionLine.accessibilityLabel() == "Stickers aren't encrypted, so your server can see them.")
        #expect(encrypted.encryptionLine.accessibilityRole() == .disclosureTriangle)
        #expect(encrypted.encryptionLine.accessibilityHelp() == "Shows more about sticker privacy")
        #expect(collapsed == "collapsed")
        #expect(expanded == "expanded")
        #expect(!encrypted.encryptionDetail.isHidden)
        #expect(encrypted.preferredSize.height > closedHeight)
    }

    /// While a room whose packs are offered here is not loaded completely, an empty shelf reads "Loading packs…", never
    /// "No Sticker Packs"; when the packs land, the picker shows them in place.
    @Test func partlyLoadedRoomSaysLoadingUntilItsPacksLand() {
        let images = RecordingInlineImages(delivering: nil)
        let empty = StickerPickerContent(shelf: StickerShelf(available: []), recents: [], encrypted: false, locale: Locale(identifier: "en_US"), loading: true)
        let picker = StickerPickerController(content: empty, images: images, presentation: .offscreen(SurfaceRecorder()))
        picker.loadViewIfNeeded()
        let view = picker.pickerView
        let loading = (view.emptyTitle.stringValue, view.emptyTitle.isHidden)

        picker.update(StickerPickerContent(shelf: StickerShelf(available: Self.packs()), recents: [], encrypted: false, locale: Locale(identifier: "en_US")))

        #expect(loading.0 == "Loading packs…")
        #expect(!loading.1)
        #expect(view.emptyTitle.isHidden)
        #expect(view.activeTab == .pack(0))
        #expect(view.tabs.map { $0.accessibilityLabel() ?? "" } == ["Recents", "Party", "Design Review"])
        #expect(view.grid.cells.map { $0.accessibilityLabel() ?? "" } == ["Waving hand", "cat_dance"])
    }

    /// A pack's tab carries Use in All Conversations, checked while the pack is used everywhere, and Manage Packs…;
    /// Recents' carries Manage Packs… alone. Choosing Use in All Conversations hands on the pack and the new choice, and
    /// the checkmark follows at once, also in the menu the tab carries after the picker refreshes (before the server's
    /// echo reaches the store). A guest's tabs carry no menu.
    @Test func tabMenusOfferUseEverywhereAndManagePacks() throws {
        var everywhere = Self.packs()
        everywhere[1] = ImagePack(
            id: everywhere[1].id, source: .enabledGlobally, name: everywhere[1].name, attribution: nil, avatar: nil, usage: everywhere[1].usage,
            images: everywhere[1].images, roomName: everywhere[1].roomName)
        let (picker, _) = Self.picker(packs: everywhere)
        picker.show(from: NSView())
        var chosen: [Bool] = []
        picker.onUseEverywhere = { _, used in chosen.append(used) }
        var managed = 0
        picker.onManagePacks = { managed += 1 }
        let guest = StickerPickerController(
            content: StickerPickerContent(shelf: StickerShelf(available: everywhere), recents: [], encrypted: false, locale: Locale(identifier: "en_US"), tabMenus: false),
            images: RecordingInlineImages(delivering: nil), presentation: .offscreen(SurfaceRecorder()))
        guest.loadViewIfNeeded()
        let tabs = picker.pickerView.tabs
        let party = try #require(tabs[1].menu)
        let room = try #require(tabs[2].menu)

        let titles = tabs.map { $0.menu?.items.map(\.title) ?? [] }
        let states = try [checked(0, of: party.items, "the party tab's menu").state, checked(0, of: room.items, "the room tab's menu").state]
        party.performActionForItem(at: 0)
        picker.update(picker.pickerView.content)
        let afterChoosing = picker.pickerView.tabs[1].menu?.items.first?.state
        room.performActionForItem(at: 2)

        #expect(titles[0] == ["Manage Packs…"])
        #expect(titles[1] == ["Use in All Conversations", "", "Manage Packs…"])
        #expect(states == [.off, .on])
        #expect(chosen == [true])
        #expect(afterChoosing == .on)
        #expect(managed == 1)
        #expect(!picker.isShown)
        #expect(guest.pickerView.tabs.allSatisfy { $0.menu == nil })
    }

    /// The packs sheet lists each reference: an available pack by its name and room, one Fabric cannot read as
    /// "Unavailable Pack" with its room ID; Remove takes the row away at once and hands on the reference, asking nothing;
    /// with no reference the sheet says so; Done closes.
    @Test func packsSheetListsReferencesAndRemovesWithoutAsking() throws {
        let party = ImagePackID(room: Self.design, stateKey: "party")
        let gone = ImagePackID(room: try RoomId("!left:fabric.test"), stateKey: "")
        let sheet = ManagePacksViewController(
            packs: [ManagedPack(id: party, state: .available(name: "Party", room: "Design Review", avatar: nil)), ManagedPack(id: gone, state: .unavailable)],
            images: RecordingInlineImages(delivering: nil))
        var removed: [ImagePackID] = []
        sheet.onRemove = { id, finished in
            removed.append(id)
            finished(true)
        }
        var done = 0
        sheet.onDone = { done += 1 }
        sheet.loadView()
        let rows = sheet.rows.map { ($0.name.stringValue, $0.room.stringValue) }
        let emptyBefore = sheet.empty.isHidden

        try checked(0, of: sheet.rows, "the packs sheet's rows").remove.performClick(nil)
        try checked(0, of: sheet.rows, "the packs sheet's rows after one removal").remove.performClick(nil)
        sheet.done.performClick(nil)

        #expect(sheet.title == "Stickers and emoji")
        #expect(rows.map(\.0) == ["Party", "Unavailable Pack"])
        #expect(rows.map(\.1) == ["Design Review", "!left:fabric.test"])
        #expect(emptyBefore)
        #expect(removed == [party, gone])
        #expect(sheet.rows.isEmpty)
        #expect(!sheet.empty.isHidden)
        #expect(sheet.empty.stringValue == "You don't use any packs in all conversations.")
        #expect(done == 1)
    }

    /// Ledger V2N-9: twelve packs in a short window open at the first pack, and the list shows whole rows: none is cut
    /// at its top or foot.
    @Test(arguments: [CGFloat(480), 800])
    func packsSheetOpensAtItsFirstPackWithWholeRows(availableHeight: CGFloat) throws {
        let packs = (0..<12).map { index in
            ManagedPack(id: ImagePackID(room: Self.design, stateKey: "pack\(index)"), state: .available(name: "Pack \(index)", room: "Design Review", avatar: nil))
        }
        let controller = ManagePacksViewController(packs: packs, images: RecordingInlineImages(delivering: nil), availableHeight: availableHeight)

        let sheet = try #require(controller.view as? FormSheetView)
        sheet.setFrameSize(sheet.fittingSize)
        sheet.layoutSubtreeIfNeeded()
        let list = controller.list
        let visible = list.contentView.documentVisibleRect
        let document = try #require(list.documentView)
        let firstRow = try #require(controller.rows.first)
        let firstFrame = firstRow.convert(firstRow.bounds, to: document)

        #expect(visible.contains(firstFrame), "the first pack \(firstFrame) is not whole in \(visible)")
        let rows = visible.height / ManagePacksViewController.rowHeight
        #expect(abs(rows - rows.rounded()) < 0.01, "the list shows \(rows) rows")
    }

    /// The empty modal retains the common width, heading, dismiss control and primary action.
    @Test func emptyPackSheetUsesTheSharedModalControls() throws {
        let controller = ManagePacksViewController(packs: [], images: RecordingInlineImages(delivering: nil))
        var dismissals = 0
        controller.onDone = { dismissals += 1 }

        let sheet = try #require(controller.view as? FormSheetView)
        sheet.setFrameSize(sheet.fittingSize)
        sheet.layoutSubtreeIfNeeded()
        sheet.close.performClick(nil)

        #expect(sheet.bounds.width == 420)
        #expect(sheet.titleLabel.font?.pointSize == 22 && sheet.close.bounds.size == CGSize(width: 28, height: 28))
        #expect(controller.done.style == .green && controller.done.keyEquivalent == "\r")
        #expect(!controller.emptyCard.isHidden && controller.emptyCard.bounds.height > controller.empty.bounds.height)
        #expect(dismissals == 1)
    }

    /// A refused write leaves the unavailable pack visible and Retry can record the same removal.
    @Test func refusedPackRemovalRetainsTheRowUntilRetryRecords() throws {
        let id = ImagePackID(room: Self.design, stateKey: "party")
        let sheet = ManagePacksViewController(packs: [ManagedPack(id: id, state: .unavailable)], images: RecordingInlineImages(delivering: nil))
        var answer: (@MainActor (Bool) -> Void)?
        var writes: [ImagePackID] = []
        sheet.onRemove = { pack, finished in
            writes.append(pack)
            answer = finished
        }
        sheet.loadView()
        let row = try #require(sheet.rows.first)

        row.remove.performClick(nil)
        let pending = sheet.rows.count == 1 && !row.remove.isEnabled && sheet.empty.isHidden
        answer?(false)
        let refused = sheet.rows.count == 1 && row.remove.title == L10n.designTryAgain() && row.remove.isEnabled
        let error = sheet.feedback.stringValue
        row.remove.performClick(nil)
        answer?(true)

        #expect(pending && refused)
        #expect(error == L10n.managePacksRemoveFailed())
        #expect(writes == [id, id] && sheet.rows.isEmpty && !sheet.empty.isHidden)
    }

    /// Twelve packs scroll while a short sheet keeps Done in view.
    @Test func packSheetKeepsDoneOutsideItsBoundedViewport() {
        let packs = (0..<12).map { ManagedPack(id: ImagePackID(room: Self.design, stateKey: "pack-\($0)"), state: .unavailable) }
        let sheet = ManagePacksViewController(packs: packs, images: RecordingInlineImages(delivering: nil), availableHeight: 480)

        let view = sheet.view
        view.setFrameSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        let done = view.convert(sheet.done.bounds, from: sheet.done)

        #expect(sheet.rows.count == 12 && sheet.list.rows.frame.height == 528)
        #expect(sheet.list.hasVerticalScroller && sheet.list.bounds.height < sheet.list.rows.frame.height)
        #expect(view.bounds.height <= 480 && view.bounds.contains(done) && !sheet.done.isHidden)
    }

    /// An unreadable catalogue stays unavailable through a query and offers Retry.
    @Test func searchingAnUnreadableCatalogueOffersRetryInsteadOfNoMatch() {
        let unavailable = StickerPickerContent(shelf: StickerShelf(available: []), recents: [], encrypted: false, locale: .current, unavailable: true)
        let imageSource = RecordingInlineImages(delivering: nil)
        let controller = StickerPickerController(content: unavailable, images: imageSource, presentation: .offscreen(SurfaceRecorder()))
        let picker = controller.pickerView
        var retries = 0
        picker.onRetryCatalogue = { retries += 1 }

        picker.filter("plane")
        let shown = !picker.retryCatalogue.isHidden
        _ = picker.retryCatalogue.accessibilityPerformPress()

        #expect(shown && retries == 1)
        #expect(picker.emptyTitle.stringValue == L10n.stickerPickerCatalogueFailed())
    }

    /// A pack landing while the person is in Recents leaves them in Recents, with its stickers as they were, and adds
    /// the pack's tab; nothing is chosen.
    @Test func packLandingWhileInRecentsKeepsRecents() {
        let first = Array(Self.packs().prefix(1))
        let shelf = StickerShelf(available: first)
        let recent = Array(shelf.stickers(of: first[0]).prefix(1))
        let (picker, _) = Self.picker(recents: recent, packs: first)
        var chosen = 0
        picker.onChoose = { _, _ in chosen += 1 }
        let view = picker.pickerView
        let before = (view.activeTab, view.tabs.count)

        picker.update(StickerPickerContent(shelf: StickerShelf(available: Self.packs()), recents: recent, encrypted: false, locale: Locale(identifier: "en_US")))

        #expect(before.0 == .recents)
        #expect(before.1 == 2)
        #expect(view.activeTab == .recents)
        #expect(view.tabs.map { $0.accessibilityLabel() ?? "" } == ["Recents", "Party", "Design Review"])
        #expect(view.grid.cells.map { $0.accessibilityLabel() ?? "" } == ["Waving hand"])
        #expect(chosen == 0)
    }

    /// The picker is centred on its button when the pane leaves room, and where it would cross the pane's leading or
    /// trailing edge it is clamped there with the 16 pt inset, so it extends to the other side of the button.
    @Test func placementStaysInsideThePane() {
        let size = CGSize(width: 344, height: 420)
        let pane = CGRect(x: 300, y: 0, width: 900, height: 900)

        let centred = StickerPickerPlacement.frame(size: size, anchor: CGRect(x: 700, y: 40, width: 24, height: 24), pane: pane)
        let leading = StickerPickerPlacement.frame(size: size, anchor: CGRect(x: 320, y: 40, width: 24, height: 24), pane: pane)
        let trailing = StickerPickerPlacement.frame(size: size, anchor: CGRect(x: 1_170, y: 40, width: 24, height: 24), pane: pane)

        #expect(centred.midX == 712)
        #expect(leading.minX == 316)
        #expect(trailing.maxX == 1_184)
        #expect([centred, leading, trailing].allSatisfy { pane.contains($0) && $0.minY == 72 })
    }

    /// The picker's line saying stickers are not encrypted is one 28 pt line where its words fit, and grows where they
    /// do not, never cut; the picker grows with it.
    @Test func encryptionLineGrowsWhereItsWordsDoNotFit() {
        let short = "Stickers aren't encrypted, so your server can see them."
        let long = String(repeating: "Stickers aren't encrypted, so your server can see them. ", count: 3)

        let fits = StickerPickerView.encryptionLineHeight(of: short, width: StickerPickerView.width)
        let wraps = StickerPickerView.encryptionLineHeight(of: long, width: StickerPickerView.width)
        let encrypted = Self.picker(encrypted: true).0.pickerView

        #expect(fits == StickerPickerView.encryptionLineHeight)
        #expect(wraps > fits)
        #expect(encrypted.preferredSize.height == StickerPickerView.maximumHeight + encrypted.lineHeight - StickerPickerView.encryptionLineHeight)
    }
}


/// A view that takes the keyboard, as the message box does, so a test reads where the keyboard went back to.
private final class KeyTakingView: NSView {
    /// It takes the keyboard.
    override var acceptsFirstResponder: Bool {
        true
    }
}
