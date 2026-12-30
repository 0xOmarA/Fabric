import AppKit
import FabricComponents
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricRichText
import FabricStrings
import FabricSync
import FabricTextLayout
import FabricTestScratchTesting
import ImageIO
import Testing

@testable import FabricUI

/// The conversation's messages as an assistive application meets them, in the main window's own flipped content view
/// (`MessageContextMenuTests.hostInTheMainWindowsField`), read and acted on through the requests AppKit answers for a
/// client (`AccessibilityElement`, the acceptance driver's in-app backend): Show Menu opens the message's menu, a
/// picture is an image once drawn and "loading" before, a link's frame follows the message, the sender's picture is
/// where a click at the row's offset lands, and the reaction picker chooses on Confirm and on an emoji's press.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TimelineAssistiveTests {
    static let room = try! RoomId("!assistive:example.org")

    static func row(_ event: String) -> TimelineRowID {
        .item(.event(try! EventId(event)))
    }

    /// Bob's words, his picture, and Alice's message with a link.
    static func events() -> [ListsMessage] {
        let base: Int64 = 1_700_000_100_000
        return [
            ListsMessage("$words", in: room, from: ListsStore.bob, body: "lunch at noon", at: base + 1_000),
            ListsMessage(
                "$picture", in: room, from: ListsStore.bob, type: "m.room.message",
                content: #"{"msgtype":"m.image","body":"cat.png","url":"mxc:\/\/example.org\/cat","info":{"w":400,"h":300,"mimetype":"image/png","size":9}}"#,
                at: base + 120_000),
            ListsMessage(
                "$linked", in: room, from: ListsStore.alice, type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"see site","format":"org.matrix.custom.html","formatted_body":"see <a href='https:\/\/example.org\/x'>site</a> now"}"#,
                at: base + 240_000),
        ]
    }

    /// Bob's `count` short messages before everything else, so the transcript is taller than the window.
    static func fillers(_ count: Int) -> [ListsMessage] {
        (0..<count).map { ListsMessage("$filler\($0)", in: room, from: ListsStore.bob, body: "filler \($0)", at: 1_700_000_000_000 + Int64($0) * 1_000) }
    }

    /// A window over a store holding `before` and `events()`, its timeline in the main window's flipped field, every row
    /// laid out.
    static func scene(before: [ListsMessage] = []) async throws -> (store: ListsStore, window: TimelineWindow) {
        let store = try await ListsStore.make()
        try await store.join(room, name: "Assistive", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync(before + events())
        let window = TimelineWindow(store: store)
        let model = await window.show(room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        _ = MessageContextMenuTests.hostInTheMainWindowsField(window)
        return (store, window)
    }

    /// The loaded row view of `event`.
    static func rowView(_ event: String, in window: TimelineWindow) -> TimelineRowView? {
        window.timeline.displayed.firstIndex { $0.id == row(event) }.flatMap {
            window.timeline.table.rowView(atRow: $0, makeIfNecessary: false) as? TimelineRowView
        }
    }

    /// The message element of `row` as a client reads it.
    static func client(of row: TimelineRowView) throws -> AccessibilityElement {
        let element = try #require(row.messageElement)
        return try #require(AccessibilityElement(element))
    }

    /// Every element under `element` as a client walks it, depth first.
    static func descendants(of element: AccessibilityElement) -> [AccessibilityElement] {
        element.children.flatMap { [$0] + descendants(of: $0) }
    }

    /// The middle of `screen` (a screen frame, as a client reads it) in `window`'s coordinates.
    static func middle(of screen: NSRect, in window: NSWindow) -> NSPoint {
        let local = window.convertFromScreen(screen)
        return NSPoint(x: local.midX, y: local.midY)
    }

    /// The menu card `window` shows once Show Menu's deferred opening has run: the card opens after the request is
    /// answered, a turn of the main queue later, or later still when AppKit itself defers its menu request, which a
    /// whole-target run on a loaded Mac showed (2026-11-15). Bounded by main-actor turns, not by time; nil if none shows.
    static func cardOnceShown(in window: NSWindow) async -> MenuCard? {
        for _ in 0..<500 {
            if let card = MenuCard.showing(in: window) {
                return card
            }
            await Task { @MainActor in }.value
        }
        return MenuCard.showing(in: window)
    }

    /// Closes the window and releases the store.
    static func close(_ scene: (store: ListsStore, window: TimelineWindow)) {
        MenuCard.showing(in: scene.window.window)?.close(.cancelled)
        scene.window.close()
        let store = scene.store
        Task { await store.release() }
    }

    @Test(arguments: [false, true])
    func aDeferredReplyBelongsToTheRequestedMessage(reused: Bool) async throws {
        let scene = try await Self.scene()
        defer { Self.close(scene) }
        let row = try #require(Self.rowView("$words", in: scene.window))
        let next = try #require(Self.rowView("$linked", in: scene.window)?.configuration)
        let client = try Self.client(of: row)
        let action = try #require(client.actions.first { $0.hasPrefix("Name:Reply in Thread\n") })
        try #require(client.perform(action))
        if reused {
            row.prepareForReuse()
            row.configure(next)
        }
        await Task { @MainActor in }.value
        let replies = scene.window.actions.performed.filter { $0.action == .replyInThread }
        #expect(replies.map(\.row) == (reused ? [] : [Self.row("$words")]))
    }

    // MARK: Show Menu (row B8)

    /// A message lists Show Menu; Show Menu answers, then opens the message's menu as Slack's card with the items the
    /// right click shows, ending with who has seen it, its corner at the message's text on the row's top. The Seen by
    /// row reads "Seen by" until the store answers, which may come between the test's menu and the card's. The card
    /// must open from the element's own answer, on the main queue's next turn: any delayed request AppKit holds for the
    /// element (its own Show Menu asks for the menu from a run loop timer, which the main queue's work overtook in a
    /// whole-target run) is cancelled before that turn, so a Show Menu that opens the card only through AppKit's timer
    /// opens nothing here, every time.
    @Test func showMenuOnAMessageOpensItsMenuWithWhoHasSeenIt() async throws {
        let scene = try await Self.scene()
        let window = scene.window
        let row = try #require(Self.rowView("$words", in: window))
        let client = try Self.client(of: row)
        let expected = (row.messageMenu()?.items ?? []).filter { !$0.isSeparatorItem }.map(\.title)

        let listed = client.actions
        let answered = client.perform("AXShowMenu")
        let before = MenuCard.showing(in: window.window)
        row.messageElement.map { NSObject.cancelPreviousPerformRequests(withTarget: $0) }
        await Task { @MainActor in }.value
        let card = MenuCard.showing(in: window.window)
        let shown = (card?.view.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() }
        let corner = card.map { row.convert($0.view.convert(NSPoint(x: $0.view.bounds.minX, y: $0.view.bounds.minY), to: nil), from: nil) }
        Self.close(scene)

        #expect(listed.contains("AXShowMenu"), "the message's actions: \(listed)")
        #expect(answered)
        #expect(before == nil, "the card opened before Show Menu answered")
        #expect(Array(shown.dropLast()) == Array(expected.dropLast()))
        #expect(shown.contains(L10n.actionReply()))
        #expect([L10n.actionsMenuSeenByReading(), L10n.actionsMenuNotSeenYet()].contains(shown.last ?? ""), "the card ends with \(String(describing: shown.last))")
        #expect(corner.map { abs($0.x - TimelineRowMetrics.textLeading) < 1 } == true, "the card's corner in the row: \(String(describing: corner))")
    }

    /// Each row of the message menu's card says where the card draws it: a client's click at the middle of a row's
    /// frame lands on that row, the first and the last too, and still does after the card moved. (A frame stored once in
    /// the flipped card's space was read from its bottom: the middles of the top rows met the bottom rows.)
    @Test func aClickAtTheMiddleOfAMenuRowsFrameLandsOnThatRow() async throws {
        let scene = try await Self.scene()
        let window = scene.window
        let row = try #require(Self.rowView("$words", in: window))
        _ = try Self.client(of: row).perform("AXShowMenu")
        let card = try #require(await Self.cardOnceShown(in: window.window))
        let landings = { () -> [String] in
            (card.view.accessibilityChildren() ?? []).compactMap { $0 as? MenuCardElement }.map { element in
                let point = Self.middle(of: element.accessibilityFrame(), in: window.window)
                let landed = card.view.item(at: card.view.convert(point, from: nil))
                return "\(element.index) lands on \(landed.map(String.init) ?? "nothing")"
            }
        }

        let first = landings()
        card.view.setFrameOrigin(NSPoint(x: card.view.frame.minX + 13, y: card.view.frame.minY + 41))
        let moved = landings()
        Self.close(scene)

        #expect(first.count > 2, "\(first)")
        #expect(first.allSatisfy { $0.hasSuffix("on \($0.split(separator: " ")[0])") }, "\(first)")
        #expect(moved.allSatisfy { $0.hasSuffix("on \($0.split(separator: " ")[0])") }, "after the card moved: \(moved)")
    }

    /// The day divider has no menu, so it lists no Show Menu and refuses one.
    @Test func aRowWithoutAMenuListsNoShowMenu() async throws {
        let scene = try await Self.scene()
        let window = scene.window
        let divider = try #require(
            window.rowViews().values.first {
                if case .daySeparator = $0.item?.content { true } else { false }
            })
        let client = try Self.client(of: divider)

        let listed = client.actions
        let answered = client.perform("AXShowMenu")
        await Task { @MainActor in }.value
        let card = MenuCard.showing(in: window.window)
        Self.close(scene)

        #expect(!listed.contains("AXShowMenu"))
        #expect(!answered)
        #expect(card == nil)
    }

    // MARK: A picture (row C2)

    /// A picture message whose picture has not arrived says "loading" and lists no image; once drawn it lists the
    /// picture as an image named by its description, framed where the row draws it, and no longer says "loading".
    @Test func aPictureIsAnImageOnceDrawnAndSaysLoadingBefore() async throws {
        let scene = try await Self.scene()
        let window = scene.window
        let row = try #require(Self.rowView("$picture", in: window))
        let client = try Self.client(of: row)
        let images = { client.children.filter { $0.role == "AXImage" } }
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        let pixels = try #require(CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })

        let loading = (label: client.label, images: images().count)
        row.showImage(pixels)
        let drawn = images()
        let frame = drawn.first?.frame.map { Self.middle(of: $0, in: window.window) }
        let media = try #require(row.mediaFrame.map { row.convert($0, to: nil) })
        let label = client.label
        Self.close(scene)

        #expect(loading.label.hasSuffix(", " + L10n.previewImage() + ", " + L10n.a11yPictureLoading()), "\(loading.label)")
        #expect(loading.images == 0)
        #expect(drawn.map(\.label) == ["cat.png"])
        #expect(drawn.map(\.enabled) == [true])
        #expect(frame.map { abs($0.x - media.midX) < 1 && abs($0.y - media.midY) < 1 } == true, "image at \(String(describing: frame)), drawn at \(media)")
        #expect(label.hasSuffix(", " + L10n.previewImage()), "\(label)")
    }

    // MARK: A link's frame (message-link-ax-frame)

    /// A link's element, held by a client from an earlier read, says where the link is drawn now: after a later message
    /// pushed its message up and after a scroll, a click at its frame's middle is on the link.
    @Test func aLinksFrameFollowsTheMessageItIsDrawnIn() async throws {
        let scene = try await Self.scene(before: Self.fillers(30))
        let window = scene.window
        let row = try #require(Self.rowView("$linked", in: window))
        let link = try #require(Self.client(of: row).children.first { $0.role == "AXLink" })
        let onLink = { () -> (RegionTarget?, NSPoint?) in
            guard let frame = link.frame, let shown = Self.rowView("$linked", in: window) else {
                return (nil, nil)
            }
            let point = Self.middle(of: frame, in: window.window)
            return (shown.textView.linkTarget(at: point), point)
        }

        let first = onLink()
        try await scene.store.sync([ListsMessage("$later", in: Self.room, from: ListsStore.bob, body: "a later message", at: 1_700_000_400_000)])
        await window.run { window.timeline.displayed.contains { $0.id == Self.row("$later") } }
        window.layout()
        let afterLater = onLink()
        let clip = window.timeline.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: max(clip.bounds.minY - 30, 0)))
        window.timeline.scrollView.reflectScrolledClipView(clip)
        window.layout()
        let afterScroll = onLink()
        Self.close(scene)

        for (name, found) in [("first", first), ("after a later message", afterLater), ("after a scroll", afterScroll)] {
            #expect(found.0.map(Self.url) == "https://example.org/x", "\(name): the frame's middle \(String(describing: found.1)) is on \(String(describing: found.0))")
        }
        #expect(first.1 != afterLater.1, "the later message did not move the link: the test would prove nothing")
    }

    /// The URL of an opened link.
    static func url(_ target: RegionTarget) -> String? {
        guard case .link(let link) = target else {
            return nil
        }
        return link.url.rawValue
    }

    // MARK: The sender's picture (row B24)

    /// Row B24's real clicks land at fixed offsets from the message's top-left (the picture at 38, 26; the name at 70,
    /// 14): there the window's hit test finds the picture's and the name's click targets, which take the first click
    /// of a window that is not key, and a press there opens Bob's profile.
    @Test func thePictureAndTheNameAreWhereRowB24ClicksAndTakeTheFirstClick() async throws {
        let scene = try await Self.scene()
        let window = scene.window
        let row = try #require(Self.rowView("$words", in: window))
        let frame = try #require(Self.client(of: row).frame)
        let local = window.window.convertFromScreen(frame)
        let at = { (x: CGFloat, y: CGFloat) in NSPoint(x: local.minX + x, y: local.maxY - y) }

        var reached: [NSView?] = []
        var firstClick: [Bool] = []
        for point in [at(38, 26), at(70, 14)] {
            let down = try #require(
                NSEvent.mouseEvent(
                    with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1))
            let up = try #require(
                NSEvent.mouseEvent(
                    with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 0))
            let hit = window.window.contentView?.hitTest(point)
            reached.append(hit)
            firstClick.append(hit?.acceptsFirstMouse(for: down) ?? false)
            if let target = hit as? SenderTargetView {
                target.mouseDown(with: down)
                target.mouseUp(with: up)
            }
        }
        let opened = window.actions.opened
        Self.close(scene)

        let first = try #require(reached.first, "no click reached a target")
        let last = try #require(reached.last, "no click reached a target")
        #expect(first === row.senderPictureTarget, "the picture's click reached \(String(describing: first))")
        #expect(last === row.senderNameTarget, "the name's click reached \(String(describing: last))")
        #expect(firstClick == [true, true])
        #expect(opened == [.mention(.user(ListsStore.bob)), .mention(.user(ListsStore.bob))])
    }

    // MARK: The reaction picker (rows K6, D8)

    /// Words set in the picker's search through Accessibility and Confirm choose the first emoji found, as Return does,
    /// asked through the field's NSAccessibility method (the in-app driver) and as AppKit hands a request from out of
    /// process (`accessibilityPerformAction:`); pressing an emoji's element in the grid chooses that emoji. Each choice
    /// closes its picker. The words reach the field as AppKit hands a client's value over (`AccessibleTextField`); the
    /// test window is never shown, so AppKit's own check of whether a client may set it answers no here.
    @Test func confirmInTheSearchChoosesTheFirstFoundAndAnEmojiTakesItsPress() async throws {
        let scene = try await Self.scene()
        let window = scene.window
        let row = try #require(Self.rowView("$words", in: window))
        var chosen: [String?] = []
        var shownAfter: [Bool] = []

        func show() -> EmojiPickerController {
            let picker = EmojiPickerController(preferences: ComposerFormattingPreference(), presentation: .onScreen)
            picker.onChoose = { chosen.append($0) }
            picker.show(from: row, placement: .reaction(rect: nil))
            return picker
        }
        let first = show()
        let field = try #require(AccessibilityElement(first.pickerView.search))
        first.pickerView.search.setAccessibilityValue("thumbs")
        let set = first.pickerView.search.stringValue
        let found = first.pickerView.grid.chosenEntry?.emoji
        let confirmed = field.perform("AXConfirm")
        await Task { @MainActor in }.value
        shownAfter.append(first.isShown)
        let second = show()
        second.pickerView.search.setAccessibilityValue("thumbs")
        (second.pickerView.search as AnyObject).clientPerform?("AXConfirm")
        await Task { @MainActor in }.value
        shownAfter.append(second.isShown)
        let third = show()
        let picker = try #require(AccessibilityElement(third.pickerView))
        let thumbs = Self.descendants(of: picker).first { $0.role == "AXButton" && $0.label == "thumbs up" }
        let pressed = thumbs?.perform("AXPress") ?? false
        await Task { @MainActor in }.value
        shownAfter.append(third.isShown)
        Self.close(scene)

        #expect(set == "thumbs")
        #expect(found == "👍")
        #expect(confirmed)
        #expect(pressed)
        #expect(chosen == ["👍", "👍", "👍"])
        #expect(shownAfter == [false, false, false])
    }
}

/// The request AppKit sends an element when a client out of process asks it for an action, sent by selector as the
/// in-app driver sends it (`AccessibilityClientRequests`).
@objc
@MainActor
private protocol ClientActionRequest {
    /// `accessibilityPerformAction:`.
    @objc(accessibilityPerformAction:)
    optional func clientPerform(_ action: String)
}
