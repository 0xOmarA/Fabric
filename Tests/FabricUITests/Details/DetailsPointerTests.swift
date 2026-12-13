import AppKit
import FabricComponents
import FabricCore
import FabricStrings
import Testing

@testable import FabricUI

/// The details answer the pointer as Slack's do (the audit's batch B14; DESIGN C67, 3.13.2, 3.22.2 and the lead's rules of
/// 2026-11-13): a card's pressable rows light with `rowHover` under the pointer, one at a time, follow a scroll under a
/// still pointer, show a darker fill while pressed and the pointing hand, and are key-view stops with a ring; the topic's
/// links sit where the value draws them and underline while hovered; Edit and Copy link are the shared link button and
/// Copy link says "Link copied"; the drawn buttons (pills, tabs, checkbox, select box, the call chevron, the panel's header
/// buttons, the profile card's buttons) show their hover, pressed look, hand and focus ring.
///
/// The pointer moves through a flipped window, as the app's is, by `PointerPath`, which hands each view's tracking areas
/// the events AppKit would; what is read is the layer's fill or the drawn pixels, never a flag set by the test. A press
/// that would run AppKit's tracking loop is stood for by the entry point the loop calls (`highlight(_:)`).
@MainActor
@Suite(.serialized)
struct DetailsPointerTests {
    /// The commands a view sent, in order.
    final class Sent {
        /// The commands.
        var commands: [DetailsCommand] = []
    }

    /// A flipped view, as the app's window content and the details' bodies are.
    final class Flipped: NSView {
        override var isFlipped: Bool {
            true
        }
    }

    /// `cards` stacked 512 pt wide in a scroll view filling a flipped window `height` tall, light, with what their controls
    /// sent and each card's hand recorded.
    static func cardsWindow(_ cards: [DetailsCard], height: CGFloat = 400) -> (window: NSWindow, scroll: NSScrollView, views: [DetailsCardView], sent: Sent, shapes: ShapeRecord) {
        let sent = Sent()
        let shapes = ShapeRecord()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 512, height: height), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let content = Flipped(frame: CGRect(x: 0, y: 0, width: 512, height: height))
        window.contentView = content
        let scroll = NSScrollView(frame: content.bounds)
        let document = Flipped(frame: .zero)
        scroll.documentView = document
        content.addSubview(scroll)
        let views = cards.map { DetailsCardView(card: $0) { sent.commands.append($0) } }
        var y: CGFloat = 0
        for view in views {
            let viewHeight = view.height(forWidth: 512)
            view.frame = CGRect(x: 0, y: y, width: 512, height: viewHeight)
            document.addSubview(view)
            view.cursor.show = { shapes.shown.append($0) }
            y += viewHeight + 16
        }
        document.frame = CGRect(x: 0, y: 0, width: 512, height: y)
        window.layoutIfNeeded()
        content.layoutSubtreeIfNeeded()
        return (window, scroll, views, sent, shapes)
    }

    /// A card of the About tab's kinds: two disclosure rows, a static row and two action rows, the last destructive.
    static let aboutCard = DetailsCard(rows: [
        .disclosure(DetailsDisclosureRow(symbol: .lock, title: "Encrypted", command: .encryption)),
        .disclosure(DetailsDisclosureRow(title: "Shared conversations", command: .sharedConversations)),
        .staticValue(symbol: nil, title: "Members", value: "8"),
        .action(title: "Report conversation…", symbol: nil, isDestructive: false, command: .reportConversation),
        .action(title: "Leave conversation", symbol: nil, isDestructive: true, command: .leave),
    ])

    /// Points each card's tracker at `path`'s pointer, as the sidebar's tests do: no test moves the real pointer, and a
    /// window never shown has none to read.
    static func follow(_ path: PointerPath, in views: [DetailsCardView]) {
        for view in views {
            view.hover.pointerSource = { [unowned path] in path.location }
        }
    }

    /// The middle of `view`, in window coordinates.
    static func middle(of view: NSView) -> CGPoint {
        view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// The fill `view`'s layer draws, nil where it has none.
    static func fill(of view: NSView) -> NSColor? {
        view.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }.flatMap { $0.alphaComponent < 0.01 ? nil : $0.usingColorSpace(.sRGB) }
    }

    /// Whether `colour` is the plain look's fill in `state` in `view`'s appearance (C67), within 1 of 255 a channel.
    static func isFill(_ colour: NSColor?, _ state: ContentButtonState, style: ContentButtonStyle = .plain, in view: NSView) -> Bool {
        let expected = ContentButtonLook.fill(of: style, in: state, appearance: DesignAppearance(view.effectiveAppearance))?.usingColorSpace(.sRGB)
        guard let colour, let expected else {
            return colour == nil && expected == nil
        }
        return abs(colour.redComponent - expected.redComponent) <= 1 / 255 && abs(colour.greenComponent - expected.greenComponent) <= 1 / 255
            && abs(colour.blueComponent - expected.blueComponent) <= 1 / 255 && abs(colour.alphaComponent - expected.alphaComponent) <= 1 / 255
    }

    /// The rows of `views` lit now, by title.
    static func lit(_ views: [DetailsCardView]) -> [String] {
        views.flatMap(\.rowViews).filter { fill(of: $0) != nil }.map(\.title.stringValue)
    }

    /// In both orders AppKit may send exits and enters: the pressable row under the pointer, and only it, fills with
    /// `rowHover` and shows the hand; a static row never lights; the pointer leaving the card takes the fill and the hand
    /// away; moving within one row draws and lays out nothing and costs one hit test a move.
    @Test(arguments: PointerPath.Order.allCases)
    func cardRowsLightOnlyUnderThePointer(order: PointerPath.Order) throws {
        // Arrange
        let shown = Self.cardsWindow([Self.aboutCard, Self.aboutCard], height: 800)
        let rows = shown.views[0].rowViews
        let path = PointerPath(window: shown.window, order: order)
        Self.follow(path, in: shown.views)

        // Act
        path.move(to: Self.middle(of: rows[0]))
        let onFirst = Self.lit(shown.views)
        let firstFill = Self.fill(of: rows[0])
        HoverWork.reset()
        let middle = Self.middle(of: rows[0])
        path.move(through: (1...5).map { CGPoint(x: middle.x + CGFloat($0) * 20, y: middle.y + 1) })
        let within = (looks: HoverWork.lookChanges, hits: HoverWork.hitTests, layout: shown.views[0].needsLayout || rows.contains(where: \.needsLayout))
        path.move(to: Self.middle(of: rows[2]))
        let onStatic = Self.lit(shown.views)
        path.move(to: Self.middle(of: rows[4]))
        let onLeave = Self.lit(shown.views)
        let gap = shown.views[1].convert(CGPoint(x: 100, y: -8), to: nil)
        path.move(to: gap)
        let inGap = Self.lit(shown.views)
        path.move(to: Self.middle(of: shown.views[1].rowViews[3]))
        let onSecondCard = Self.lit(shown.views)
        path.move(to: CGPoint(x: -20, y: -20))
        let outside = Self.lit(shown.views)
        shown.window.close()

        // Assert
        #expect(onFirst == ["Encrypted"])
        #expect(Self.isFill(firstFill, .hovered, in: rows[0]))
        #expect(within.looks == 0 && within.hits == 5 && !within.layout, "\(within)")
        #expect(onStatic.isEmpty)
        #expect(onLeave == ["Leave conversation"])
        #expect(inGap.isEmpty)
        #expect(onSecondCard == ["Report conversation…"])
        #expect(outside.isEmpty)
        #expect(shown.shapes.shown == [.pointingHand, .arrow, .pointingHand, .arrow, .pointingHand, .arrow], "\(shown.shapes.shown)")
    }

    /// The pointer resting over the sheet's About tab while the tab scrolls under it: after the scroll the row now under
    /// the pointer is the one lit, and the one that left it is not.
    @Test func scrollingUnderAStillPointerLightsTheRowNowUnderIt() throws {
        // Arrange
        let shown = Self.cardsWindow([Self.aboutCard, Self.aboutCard, Self.aboutCard], height: 300)
        let path = PointerPath(window: shown.window)
        let first = shown.views[0].rowViews[0]
        let point = Self.middle(of: first)
        Self.follow(path, in: shown.views)
        path.move(to: point)
        let before = Self.lit(shown.views)

        // Act
        shown.scroll.contentView.scroll(to: CGPoint(x: 0, y: DetailsMetrics.row))
        shown.scroll.reflectScrolledClipView(shown.scroll.contentView)
        let after = Self.lit(shown.views)
        let under = shown.views.flatMap(\.rowViews).first { $0.bounds.contains($0.convert(point, from: nil)) }
        shown.window.close()

        // Assert
        #expect(before == ["Encrypted"])
        #expect(under?.title.stringValue == "Shared conversations")
        #expect(after == ["Shared conversations"], "\(after)")
    }

    /// The mouse down on an action row fills it a step darker than hovered; it comes up over the row and sends the row's
    /// command once; a press that ends off the row sends nothing.
    @Test(arguments: [false, true]) func pressedRowDrawsDarkerAndActsWhenTheMouseComesUpOverIt(dark: Bool) throws {
        // Arrange
        let shown = Self.cardsWindow([Self.aboutCard])
        shown.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let row = shown.views[0].rowViews[3]
        let path = PointerPath(window: shown.window)
        Self.follow(path, in: shown.views)
        let point = Self.middle(of: row)
        path.move(to: point)
        let hover = Self.fill(of: row)
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: shown.window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1))
        let up = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: shown.window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 0))
        let upOff = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: CGPoint(x: point.x, y: point.y + 200), modifierFlags: [], timestamp: 0, windowNumber: shown.window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0))

        // Act
        row.mouseDown(with: down)
        let pressed = Self.fill(of: row)
        row.mouseUp(with: up)
        let released = Self.fill(of: row)
        row.mouseDown(with: down)
        row.mouseUp(with: upOff)
        shown.window.close()

        // Assert
        let restingAlpha = try #require(hover?.alphaComponent)
        let pressedAlpha = try #require(pressed?.alphaComponent)
        #expect(pressedAlpha > restingAlpha)
        #expect(released == hover)
        #expect(shown.sent.commands == [.reportConversation])
    }

    /// With Keyboard Navigation on, every pressable row is a stop of the window's key-view loop and a static row is not;
    /// a focused row draws its ring inside the card's clip, and Space and Return press it; VoiceOver still reads each row
    /// as a button named by its words.
    @Test func pressableRowsAreKeyStopsThatSpaceAndReturnPress() throws {
        // Arrange
        let window = ShellWindow(size: NSSize(width: 800, height: 600))
        window.isReleasedWhenClosed = false
        window.keyboardNavigation = { true }
        let sent = Sent()
        let card = DetailsCardView(card: Self.aboutCard) { sent.commands.append($0) }
        card.frame = CGRect(x: 0, y: 0, width: 512, height: card.height(forWidth: 512))
        window.contentView?.addSubview(card)
        card.layoutSubtreeIfNeeded()
        let rows = card.rowViews
        let space = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: " ",
            charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        let enter = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))

        // Act
        let stops = rows.map(\.canBecomeKeyView)
        let took = window.makeFirstResponder(rows[1])
        rows[1].keyDown(with: space)
        rows[4].keyDown(with: enter)
        let ring = rows[1].focusRingMaskBounds
        window.keyboardNavigation = { false }
        let off = rows.map(\.canBecomeKeyView)
        window.close()

        // Assert
        #expect(stops == [true, true, false, true, true])
        #expect(off.allSatisfy { !$0 })
        #expect(took)
        #expect(sent.commands == [.sharedConversations, .leave])
        #expect(rows[1].bounds.contains(ring) && ring.width > 0)
        #expect(rows.map { $0.accessibilityRole() } == [.button, .button, .staticText, .button, .button])
        #expect(rows[3].accessibilityLabel() == "Report conversation…")
    }

    /// A Topic whose second line carries a link after bold words: each link's rectangle covers the link's own ink as the
    /// value draws it (blue ink lies inside a link's rectangles, and every rectangle holds some), the click there reaches
    /// the link and opens it, the pointer over it underlines it and shows the hand, and the pointer leaving drops the
    /// underline; a point on the same line beside the link reaches no link.
    @Test func topicLinksSitWhereTheyAreDrawnAndUnderlineWhileHovered() throws {
        // Arrange
        let value = "Read the whole runbook carefully before the launch, then file notes at https://example.org/notes and https://example.org/second-page before Friday"
        let bold = (value as NSString).range(of: "the whole runbook carefully")
        let card = DetailsCard(rows: [
            .label(DetailsLabelRow(
                label: "Topic", value: value, link: DetailsLink(title: "Edit", command: .editTopic), linksActive: true,
                emphasis: [DetailsEmphasis(location: bold.location, length: bold.length, bold: true, italic: false)]))
        ])
        let shown = Self.cardsWindow([card])
        let row = shown.views[0].rowViews[0]
        let detail = try #require(row.detail)
        let links = row.topicLinks
        var hands: [PointerShape] = []
        for link in links {
            link.pointerHand.cursor.show = { hands.append($0) }
        }
        let path = PointerPath(window: shown.window)

        // Act
        let ink = try Self.linkInk(of: detail)
        let rects = row.linkRects.map { row.convert($0.rect, to: detail) }
        let second = try #require(links.last)
        let secondPoint = second.convert(CGPoint(x: second.rects[0].midX, y: second.rects[0].midY), to: nil)
        path.move(to: secondPoint)
        let underlined = links.map(\.isUnderlined)
        let drawnUnderline = Self.underlinedRanges(of: detail)
        let shape = second.pointerHand.shape(at: secondPoint)
        let besideLink = row.convert(CGPoint(x: detail.frame.maxX - 2, y: row.convert(secondPoint, from: nil).y), to: nil)
        let besideHit = PointerPath(window: shown.window).view(at: besideLink)
        path.move(to: Self.middle(of: shown.views[0]).applying(.init(translationX: 0, y: -60)))
        let afterUnderline = Self.underlinedRanges(of: detail)
        let pressed = path.press(at: secondPoint)
        shown.window.close()

        // Assert
        #expect(links.count == 2)
        #expect(rects.count >= 2)
        #expect(rects.contains { $0.minY >= DetailsMetrics.rowLine - 1 }, "a link sits on a line after the first: \(rects)")
        #expect(ink.count > 20, "link-coloured pixels: \(ink.count)")
        let outside = ink.filter { point in !rects.contains { $0.insetBy(dx: -1.5, dy: -1.5).contains(point) } }
        #expect(outside.isEmpty, "link ink outside the links' rectangles: \(outside.prefix(5)) of \(ink.count); rectangles \(rects)")
        #expect(rects.allSatisfy { rect in ink.contains { rect.contains($0) } }, "a rectangle holding no link ink: \(rects)")
        #expect(underlined == [false, true])
        #expect(drawnUnderline == [(value as NSString).range(of: "https://example.org/second-page")])
        #expect(shape == .pointingHand)
        #expect(!(besideHit is DetailsTopicLink))
        #expect(afterUnderline.isEmpty)
        #expect(pressed === second)
        #expect(shown.sent.commands == [.openLink("https://example.org/second-page")])
        #expect(second.acceptsFirstMouse(for: nil))
        #expect(second.accessibilityRole() == .link)
    }

    /// The points (in `detail`'s coordinates, top-left) where the value draws in its link colour.
    static func linkInk(of detail: NSTextField) throws -> [CGPoint] {
        let bitmap = try #require(detail.bitmapImageRepForCachingDisplay(in: detail.bounds))
        detail.cacheDisplay(in: detail.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / detail.bounds.width
        var points: [CGPoint] = []
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                guard let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), colour.alphaComponent > 0.5,
                    colour.blueComponent - colour.redComponent > 0.25
                else {
                    continue
                }
                let top = (CGFloat(y) + 0.5) / scale
                points.append(CGPoint(x: (CGFloat(x) + 0.5) / scale, y: detail.isFlipped ? top : detail.bounds.height - top))
            }
        }
        return points
    }

    /// The ranges of `detail`'s value drawn underlined.
    static func underlinedRanges(of detail: NSTextField) -> [NSRange] {
        guard let value = try? AttributedString(detail.attributedStringValue, including: \.appKit) else {
            return []
        }
        return value.runs.filter { ($0.appKit.underlineStyle?.rawValue ?? 0) != 0 }.map { NSRange($0.range, in: value) }
    }

    /// Edit and Copy link are the shared link button: underlined while the pointer is over them, with the hand, taking
    /// the first click. Copy link copies, then "Link copied" shows before it, inside the row, until the pointer leaves the
    /// link; a second copy shows one bubble, not two. Edit shows nothing.
    @Test func copyLinkSaysLinkCopiedBesideItAndTheLinksUnderline() throws {
        // Arrange
        let card = DetailsCard(rows: [
            .label(DetailsLabelRow(label: "Name", value: "Design Review", link: DetailsLink(title: "Edit", command: .editName))),
            .label(DetailsLabelRow(label: "Address", value: "#design:example.org", link: DetailsLink(title: "Copy link", command: .copyLink))),
        ])
        let shown = Self.cardsWindow([card])
        let edit = try #require(shown.views[0].rowViews[0].link)
        let address = shown.views[0].rowViews[1]
        let copy = try #require(address.link)
        for link in [edit, copy] {
            link.pointerHand.cursor.show = { _ in }
        }
        let path = PointerPath(window: shown.window)
        Self.follow(path, in: shown.views)

        // Act
        path.move(to: Self.middle(of: copy))
        let hovered = (edit: edit.isUnderlined, copy: copy.isUnderlined)
        path.move(to: Self.middle(of: edit))
        let moved = (edit: edit.isUnderlined, copy: copy.isUnderlined)
        path.press(at: Self.middle(of: edit))
        let afterEdit = shown.views[0].rowViews[0].copiedBubble
        path.press(at: Self.middle(of: copy))
        path.press(at: Self.middle(of: copy))
        let bubble = address.copiedBubble
        let bubbles = address.subviews.count { $0 is DetailsCopiedBubble }
        path.move(to: CGPoint(x: Self.middle(of: copy).x - 1, y: Self.middle(of: copy).y))
        let stillOver = address.copiedBubble
        path.move(to: Self.middle(of: edit))
        let afterLeaving = address.copiedBubble
        path.move(to: Self.middle(of: copy))
        let afterReturn = address.copiedBubble
        shown.window.close()

        // Assert
        #expect(hovered.copy && !hovered.edit)
        #expect(moved.edit && !moved.copy)
        #expect(afterEdit == nil)
        #expect(shown.sent.commands == [.editName, .copyLink, .copyLink])
        #expect(bubble?.text == L10n.designToastLinkCopied())
        #expect(bubbles == 1)
        #expect(bubble.map { address.bounds.contains($0.frame) && $0.frame.maxX <= copy.frame.minX } == true)
        #expect(stillOver === bubble, "a move within the link keeps the bubble")
        #expect(afterLeaving == nil, "the bubble leaves with the pointer")
        #expect(afterReturn == nil, "coming back shows no bubble")
        #expect(edit.acceptsFirstMouse(for: nil) && copy.acceptsFirstMouse(for: nil))
    }

    /// Copy link pressed from the keyboard (no pointer near it): "Link copied" shows and leaves by itself when C70's time
    /// is up on the window's clock; pressed again with the pointer resting on the link, it stays past its time while the
    /// pointer is there and leaves once the pointer leaves.
    @Test func linkCopiedLeavesWhenItsTimeIsUpOrThePointerLeaves() throws {
        // Arrange
        let card = DetailsCard(rows: [
            .label(DetailsLabelRow(label: "Name", value: "Design Review", link: DetailsLink(title: "Edit", command: .editName))),
            .label(DetailsLabelRow(label: "Address", value: "#design:example.org", link: DetailsLink(title: "Copy link", command: .copyLink))),
        ])
        let shown = Self.cardsWindow([card])
        var departures: [(after: Duration, fire: @MainActor () -> Void)] = []
        shown.views[0].schedule = { after, fire in
            departures.append((after, fire))
            return ToastDeparture {}
        }
        let address = shown.views[0].rowViews[1]
        let copy = try #require(address.link)
        let edit = try #require(shown.views[0].rowViews[0].link)
        copy.pointerHand.cursor.show = { _ in }
        edit.pointerHand.cursor.show = { _ in }
        let path = PointerPath(window: shown.window)
        Self.follow(path, in: shown.views)

        // Act
        copy.performClick(nil)
        let shownByKey = address.copiedBubble != nil
        departures.last?.fire()
        let afterTime = address.copiedBubble
        path.move(to: Self.middle(of: copy))
        path.press(at: Self.middle(of: copy))
        let shownByPointer = address.copiedBubble != nil
        departures.last?.fire()
        let afterTimeUnderPointer = address.copiedBubble != nil
        path.move(to: Self.middle(of: edit))
        let afterLeaving = address.copiedBubble
        shown.window.close()

        // Assert
        #expect(departures.map(\.after) == [ToastView.onScreen, ToastView.onScreen])
        #expect(shownByKey)
        #expect(afterTime == nil, "the time is up and no pointer holds it")
        #expect(shownByPointer)
        #expect(afterTimeUnderPointer, "the pointer on the link holds it past its time")
        #expect(afterLeaving == nil)
    }

    /// Shared conversations' Show More is a link (underlined on hover, first click) and Try Again a small outlined button;
    /// each sends its command.
    @Test func showMoreIsALinkAndTryAgainAButton() throws {
        // Arrange
        let shown = Self.cardsWindow([
            DetailsCard(rows: [.link(title: "Show More", command: .showMore)]),
            DetailsCard(rows: [.note("The server did not answer."), .button(title: "Try Again", command: .tryAgain)]),
        ])
        let more = try #require(shown.views[0].rowViews[0].link)
        let again = try #require(shown.views[1].rowViews[1].button)
        more.pointerHand.cursor.show = { _ in }
        again.pointerHand.cursor.show = { _ in }
        let path = PointerPath(window: shown.window)
        Self.follow(path, in: shown.views)

        // Act
        path.move(to: Self.middle(of: more))
        let underlined = more.isUnderlined
        path.press(at: Self.middle(of: more))
        path.press(at: Self.middle(of: again))
        let rowsLit = Self.lit(shown.views)
        shown.window.close()

        // Assert
        #expect(underlined)
        #expect(more.acceptsFirstMouse(for: nil))
        #expect(again.style == .smallOutlined)
        #expect(shown.sent.commands == [.showMore, .tryAgain])
        #expect(rowsLit.isEmpty, "a row holding a control does not light itself")
    }

    /// The sheet header's pills fill `rowHover` while hovered and a step darker while pressed, back to `cardBackground` once
    /// the pointer leaves, with the hand, without laying anything out; their focus ring is their rounded rect. Close uses
    /// the modal close style, Back the plain style. An unselected tab's name draws in `bodyText` while hovered and `metaText` after.
    @Test func headerPillsTabsAndCloseAnswerThePointer() throws {
        // Arrange
        let header = DetailsSheetHeaderView(mode: .tabs(DetailsSheetTests.roomContent(), selected: .about), command: { _ in }, chose: { _ in })
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 580, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let content = Flipped(frame: CGRect(x: 0, y: 0, width: 580, height: 200))
        window.contentView = content
        header.frame = CGRect(x: 0, y: 0, width: 580, height: header.height)
        content.addSubview(header)
        content.layoutSubtreeIfNeeded()
        let pill = header.notifications
        var hands: [PointerShape] = []
        pill.pointerHand.cursor.show = { hands.append($0) }
        let members = try #require(header.tabButtons.first { $0.tab == .members })
        let path = PointerPath(window: window)

        // Act
        let rest = Self.fill(of: pill)
        path.move(to: Self.middle(of: pill))
        pill.pointerHand.cursorUpdate(with: try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: Self.middle(of: pill), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 0, pressure: 0)))
        let hovered = Self.fill(of: pill)
        let laidOut = pill.needsLayout || header.needsLayout
        pill.highlight(true)
        let pressed = Self.fill(of: pill)
        pill.highlight(false)
        path.move(to: Self.middle(of: members))
        let left = Self.fill(of: pill)
        let tabHovered = members.drawnNameColour?.usingColorSpace(.sRGB)
        path.move(to: CGPoint(x: -10, y: -10))
        let tabAfter = members.drawnNameColour?.usingColorSpace(.sRGB)
        let mask = Self.maskCoverage(of: pill)
        window.close()

        // Assert
        let appearance = DesignAppearance(NSAppearance(named: .aqua)!)
        #expect(Self.isFill(rest, .rest, style: .outlined, in: pill))
        #expect(Self.isFill(hovered, .hovered, style: .outlined, in: pill))
        #expect(Self.isFill(pressed, .pressed, style: .outlined, in: pill))
        #expect(Self.isFill(left, .rest, style: .outlined, in: pill))
        #expect(!laidOut)
        #expect(hands.first == .pointingHand)
        #expect(tabHovered == FabricColor.resolved(.bodyText, in: appearance).color.usingColorSpace(.sRGB))
        #expect(tabAfter == FabricColor.resolved(.metaText, in: appearance).color.usingColorSpace(.sRGB))
        #expect(mask.centre && !mask.corner, "the ring follows the pill's rounded rect")
        #expect(header.close.style == .modalClose && header.back.style == .plain)
        #expect(header.close.toolTip == L10n.detailsClose() && header.close.accessibilityLabel() == L10n.detailsClose())
        #expect(header.close.keyEquivalent == "\u{1b}")
    }

    /// Whether `view`'s focus ring mask covers its centre and its top-left corner pixel.
    static func maskCoverage(of view: NSView) -> (centre: Bool, corner: Bool) {
        let size = view.bounds.size
        // The mask's rounded rect is symmetric, so the context's unflipped rows read the same corner.
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds), let context = NSGraphicsContext(bitmapImageRep: rep) else {
            return (false, false)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.clear.set()
        view.bounds.fill(using: .copy)
        NSColor.black.setFill()
        view.drawFocusRingMask()
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        let scale = CGFloat(rep.pixelsWide) / size.width
        let alpha = { (x: CGFloat, y: CGFloat) in rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? 0 }
        return (alpha(size.width / 2, size.height / 2) > 0.5, alpha(0.2, 0.2) > 0.5)
    }

    /// The checkbox's and the select box's focus rings follow their drawn shapes; the select box draws pressed while its
    /// menu is open and at rest once it closed; both show the hand.
    @Test func checkboxAndSelectBoxDrawRingsAndTheBoxPressesWhileItsMenuIsOpen() throws {
        // Arrange
        let checkbox = DetailsCheckbox(isOn: false, label: "Send read receipts")
        checkbox.frame = CGRect(x: 0, y: 0, width: 14, height: 14)
        let menu = NSMenu()
        menu.addItem(withTitle: "Everyone", action: nil, keyEquivalent: "")
        let box = DetailsSelectBox(choice: "Everyone", choices: menu, label: "Notifications")
        box.frame = CGRect(x: 0, y: 0, width: 224, height: 36)
        box.appearance = NSAppearance(named: .aqua)
        box.layoutSubtreeIfNeeded()
        var whileOpen: NSColor?
        var presented = 0
        box.present = { _, _, _ in
            presented += 1
            whileOpen = Self.fill(of: box)
        }

        // Act
        let rest = Self.fill(of: box)
        box.performClick(nil)
        let after = Self.fill(of: box)
        let boxMask = Self.maskCoverage(of: box)
        let checkMask = Self.maskCoverage(of: checkbox)

        // Assert
        #expect(presented == 1)
        #expect(Self.isFill(whileOpen, .pressed, style: .outlined, in: box))
        #expect(Self.isFill(rest, .rest, style: .outlined, in: box))
        #expect(Self.isFill(after, .rest, style: .outlined, in: box))
        #expect(boxMask.centre && !boxMask.corner)
        #expect(checkMask.centre && !checkMask.corner)
        #expect(checkbox.focusRingMaskBounds.width == DetailsCheckbox.side)
        #expect(box.accessibilityRole() == .popUpButton && checkbox.accessibilityRole() == .checkBox)
    }

    /// The call split's chevron fills `rowHover` while hovered and darker while pressed, and nothing once disabled; the
    /// panel header's back and close and the profile card's buttons do the same with their own rest looks; the card's
    /// name carries "Ava is verified" for a verified person.
    @Test func chevronPanelButtonsAndCardButtonsAnswerThePointer() throws {
        // Arrange
        let split = DetailsCallSplitButton(item: .menu(.enabled))
        let header = ProfilePanelHeaderView()
        let card = ProfileCardController(
            content: ProfileCardContent(
                name: "Ava Chen", userID: "@ava:example.org", avatar: .person("@ava:example.org"), isVerified: true, presence: nil,
                status: nil, localTime: nil, offersMessage: true)) { _ in }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let content = Flipped(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
        window.contentView = content
        split.frame = CGRect(x: 10, y: 10, width: 160, height: 30)
        header.frame = CGRect(x: 0, y: 60, width: 400, height: 44)
        header.showPage("Encryption")
        card.view.frame.origin = CGPoint(x: 0, y: 120)
        for view in [split, header, card.view] {
            content.addSubview(view)
        }
        content.layoutSubtreeIfNeeded()
        let button = try #require(card.buttons.last)
        let path = PointerPath(window: window)
        let looks = { [split.chevron, header.back, header.close, button].map { Self.fill(of: $0) } }

        // Act
        let rest = looks()
        path.move(to: Self.middle(of: split.chevron))
        let chevronHovered = Self.fill(of: split.chevron)
        split.chevron.highlight(true)
        let chevronPressed = Self.fill(of: split.chevron)
        split.chevron.highlight(false)
        path.move(to: Self.middle(of: header.back))
        let backHovered = Self.fill(of: header.back)
        let chevronLeft = Self.fill(of: split.chevron)
        path.move(to: Self.middle(of: button))
        let buttonHovered = Self.fill(of: button)
        button.highlight(true)
        let buttonPressed = Self.fill(of: button)
        button.highlight(false)
        path.move(to: CGPoint(x: -10, y: -10))
        let after = looks()
        split.chevron.isEnabled = false
        split.chevron.pointerHoverChanged(true)
        let disabled = Self.fill(of: split.chevron)
        let name = Self.descendants(of: card.view).compactMap { $0 as? NSTextField }.first { $0.attributedStringValue.string.hasPrefix("Ava Chen") }
        window.close()

        // Assert
        #expect(rest[0] == nil && rest[1] == nil && rest[2] == nil)
        #expect(Self.isFill(rest[3], .rest, style: .outlined, in: button))
        #expect(Self.isFill(chevronHovered, .hovered, in: split.chevron))
        #expect(Self.isFill(chevronPressed, .pressed, in: split.chevron))
        #expect(chevronLeft == nil)
        #expect(Self.isFill(backHovered, .hovered, in: header.back))
        #expect(Self.isFill(buttonHovered, .hovered, style: .outlined, in: button))
        #expect(Self.isFill(buttonPressed, .pressed, style: .outlined, in: button))
        #expect(after[0] == nil && after[1] == nil && after[2] == nil)
        #expect(Self.isFill(after[3], .rest, style: .outlined, in: button))
        #expect(disabled == nil)
        #expect(name?.toolTip == L10n.trustPersonVerified(name: UserText("Ava Chen")))
        #expect(Self.maskCoverage(of: button).centre)
    }
}

extension DetailsPointerTests {
    /// Every view under `view`.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}

/// The pointer shapes a view showed, in order.
@MainActor
final class ShapeRecord {
    /// The shapes.
    var shown: [PointerShape] = []
}
