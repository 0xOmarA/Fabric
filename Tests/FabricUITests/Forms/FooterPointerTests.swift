import AppKit
import FabricComponents
import FabricPresentation
import FabricNotify
import FabricRuntime
import FabricStrings
import Testing

@testable import FabricUI

/// The list pane's footer lines, the foot banner and the "Unread mentions" capsule under the pointer (DESIGN C36, 3.20.2,
/// 3.4.8; the lead's rules of 2026-11-13), each in the window's real shell (`ShellRootController`: the footer as the list
/// item's bottom accessory, as `WindowHealth` puts it, the banner in the shell's foot slot), the pointer moving through it
/// as AppKit tracks it (`PointerPath`). What is drawn is read from the views' layers and titles, what the pointer shows
/// from the shape each control decides by the window's own hit test.
@MainActor
@Suite(.serialized)
struct FooterPointerTests {
    /// The account's wording.
    static let wording = HealthWording(server: "example.org", user: "@you:example.org")
    /// A line with a link and no close ✕.
    static let loginItems = HealthLine.of(.delivery(.loginItemNeedsApproval), wording: wording)
    /// The one dismissible line.
    static let unverified = HealthLine.of(.thisMacUnverified, wording: wording)
    /// A dismissible line the footer may fold, so it keeps its rank below the login item's (the unverified Mac's line is
    /// pinned first since the foot's order of 23 November).
    static let dismissibleReminder = HealthLine(
        glyph: .attention, text: unverified.text, button: unverified.button, dismissal: unverified.dismissal)

    /// Two lines, the second dismissible: its ✕ is drawn at rest and wherever the pointer is, so a person sees the line
    /// can be closed (N28L-3); the ✕'s plate lights only under the pointer; each link and the ✕ show the pointing hand
    /// and the sentences the arrow; both orders of AppKit's exits and enters.
    @Test(arguments: PointerPath.Order.allCases)
    func theCloseMarkShowsOnlyOnTheRowUnderThePointer(order: PointerPath.Order) throws {
        // Arrange
        let bench = try FooterBench(lines: [Self.loginItems, Self.dismissibleReminder], order: order)
        let first = try #require(bench.footer.rows.first)
        let second = try #require(bench.footer.rows.last)
        let close = try #require(second.dismissButton)
        let atRest = (first.dismissButton == nil, second.showsDismiss, try bench.plate(of: close))

        // Act
        bench.move(to: bench.point(in: first.label))
        let overFirst = (second.showsDismiss, try bench.plate(of: close))
        bench.move(to: bench.point(in: second.label))
        let overSecondSentence = (second.showsDismiss, try bench.plate(of: close))
        bench.move(to: bench.point(in: close))
        let overClose = (second.showsDismiss, try bench.plate(of: close))
        let hands = [first.button, second.button, close].map { control in control.map { bench.shape(of: $0) } }
        let arrowOnSentence = (second.button as? ContentLinkButton)?.pointerHand.shape(at: bench.point(in: second.label))
        bench.move(to: bench.point(in: first.button ?? first))
        let backOnFirst = (second.showsDismiss, try bench.plate(of: close))
        bench.move(to: bench.outside)
        let after = (second.showsDismiss, try bench.plate(of: close))
        let hovered = bench.plateColour(.hovered, for: close)
        bench.close()

        // Assert
        #expect(atRest.0 && atRest.1 && atRest.2 == nil, "at rest: \(atRest)")
        #expect(overFirst.0 && overFirst.1 == nil, "over the other row: \(overFirst)")
        #expect(overSecondSentence.0 && overSecondSentence.1 == nil, "over its sentence: \(overSecondSentence)")
        #expect(overClose.0 && FooterBench.same(overClose.1, hovered), "over the ✕: \(overClose) against \(String(describing: hovered))")
        #expect(hands == [.pointingHand, .pointingHand, .pointingHand], "\(hands)")
        #expect(arrowOnSentence == .arrow)
        #expect(backOnFirst.0 && backOnFirst.1 == nil, "back on the other row: \(backOnFirst)")
        #expect(after.0 && after.1 == nil, "kept a look after the pointer left: \(after)")
    }

    /// The ✕ is drawn while it has keyboard focus with the pointer elsewhere, and stays when focus moves on (it shows at
    /// rest, N28L-3), at the line's trailing edge after its action; its press and
    /// VoiceOver's "Dismiss" on the row each dismiss the line's fact, and its space is kept, so drawing it lays nothing
    /// out. AppKit calls `becomeFirstResponder` and `resignFirstResponder` as Tab or a click gives the ✕ focus and takes
    /// it away; the test calls them itself, since a window hands a button focus only while the Mac's keyboard navigation
    /// is on, which no test depends on.
    @Test func theCloseMarkShowsOnFocusAndDismissesTheFact() throws {
        // Arrange
        let bench = try FooterBench(lines: [Self.unverified], order: .exitsFirst)
        var dismissed: [HealthBanner] = []
        bench.footer.dismissed = { dismissed.append($0) }
        bench.footer.show([])
        bench.footer.show([Self.unverified])
        bench.layout()
        let row = try #require(bench.footer.rows.first)
        let close = try #require(row.dismissButton)
        let frameAtRest = close.frame
        let linkAtRest = row.label.frame

        // Act
        let focused = close.becomeFirstResponder()
        let whileFocused = row.showsDismiss
        _ = close.resignFirstResponder()
        let afterFocus = row.showsDismiss
        bench.move(to: bench.point(in: row.label))
        bench.layout()
        let framesWhileShown = (close.frame, row.label.frame)
        close.performClick(nil)
        let actions = row.accessibilityCustomActions() ?? []
        _ = actions.first?.handler?()
        bench.close()

        // Assert
        #expect(focused && whileFocused, "the ✕ was not drawn with keyboard focus")
        #expect(afterFocus)
        #expect(framesWhileShown.0 == frameAtRest && framesWhileShown.1 == linkAtRest)
        #expect(row.button.map { !$0.frame.intersects(close.frame) } == true, "the ✕ is clear of the action")
        #expect(close.frame.maxX == row.bounds.width - HealthLineMetrics.trailing, "the ✕ sits at the line's trailing edge")
        #expect(close.frame.size == CGSize(width: HealthLineRowView.dismissSide, height: HealthLineRowView.dismissSide))
        #expect(close.toolTip == "Dismiss" && close.accessibilityLabel() == "Dismiss")
        #expect(actions.map(\.name) == ["Dismiss"])
        #expect(dismissed == [.thisMacUnverified, .thisMacUnverified])
        #expect(Self.loginItems.dismissal == nil && Self.unverified.dismissal == .thisMacUnverified)
    }

    /// In a short list pane two notices no longer take the list's room: the first shows and the second becomes "1 more…";
    /// in a tall one both show whole, and the limit follows the pane back (Rows' report for feedback, STATES.md).
    @Test func aShortListShowsOneNoticeAndTheRestAsMore() throws {
        // Arrange
        let bench = try FooterBench(lines: [Self.loginItems, HealthLine.of(.offline, wording: Self.wording)], order: .exitsFirst)
        let whole = bench.footer.rows.map { $0.line != nil }

        // Act
        bench.footer.rowLimit = HealthLinesView.rowLimit(forListHeight: 700)
        let short = (bench.footer.rows.map { $0.line != nil }, bench.footer.rows.last?.button?.title)
        bench.footer.rowLimit = HealthLinesView.rowLimit(forListHeight: 900)
        let tall = bench.footer.rows.map { $0.line != nil }
        bench.close()

        // Assert
        #expect(whole == [true, true])
        #expect(short.0 == [true, false] && short.1 == "1 more…")
        #expect(tall == [true, true])
    }

    /// The foot's order (DECISIONS, feedback 07:55): this Mac unverified and a running sync's share are never folded and
    /// come first in that order at any limit; the reminders take the rows left and fold into "N more…"; with nothing
    /// pinned the first reminder shows above "N more…". Fails if a pinned line folds or a reminder outranks it.
    @Test func theFootNeverFoldsWhatNeedsYouNowOrARunningSync() {
        // Arrange
        let sync = HealthLine(glyph: .syncing, text: "Syncing history, 42%", progress: 0.42, pinned: true)
        let reminders = [HealthLine.of(.recoveryNotSetUp, wording: Self.wording), Self.loginItems]

        // Act
        let all = HealthLine.footerRows(reminders + [Self.unverified, sync], limit: 2)
        let shortPane = HealthLine.footerRows(reminders + [sync], limit: 1)
        let syncAndOne = HealthLine.footerRows([reminders[0], sync], limit: 2)
        let remindersOnly = HealthLine.footerRows(reminders + [HealthLine.of(.offline, wording: Self.wording)], limit: 2)
        let fits = HealthLine.footerRows(reminders, limit: 2)

        // Assert
        #expect(Self.unverified.pinned && !reminders.contains { $0.pinned })
        #expect(all.shown == [Self.unverified, sync] && all.folded == 2)
        #expect(shortPane.shown == [sync] && shortPane.folded == 2)
        #expect(syncAndOne.shown == [sync, reminders[0]] && syncAndOne.folded == 0)
        #expect(remindersOnly.shown == [reminders[0]] && remindersOnly.folded == 2)
        #expect(fits.shown == reminders && fits.folded == 0)
    }

    /// In a 760 × 480 window's foot (A128) a running sync with the recovery reminder shows the sync's share and "1 more…",
    /// never the two notices; the unverified Mac's reminder (A129) draws its whole sentence, past the two lines a
    /// reminder keeps, and is never behind "N more…". Fails if the share folds or the reminder's second half is cut.
    @Test func theShortFootKeepsTheShareAndTheWholeUnverifiedSentence() throws {
        // Arrange
        let sync = HealthLine(glyph: .syncing, text: "Syncing history, 82%", button: ("Open Settings…", .fix(.showSettings(.sync))), progress: 0.82, pinned: true)
        let recovery = HealthLine.of(.recoveryNotSetUp, wording: Self.wording)
        let bench = try FooterBench(lines: [recovery, sync], order: .exitsFirst)
        let cut = HealthLine(glyph: .attention, text: Self.unverified.text, button: Self.unverified.button, dismissal: Self.unverified.dismissal)
        let width: CGFloat = 220

        // Act
        bench.footer.rowLimit = HealthLinesView.rowLimit(forListHeight: 420)
        let short = bench.footer.rows.map { $0.line?.text ?? $0.button?.title ?? "" }
        bench.footer.show([recovery, Self.unverified])
        let withUnverified = bench.footer.rows.map { $0.line?.text ?? $0.button?.title ?? "" }
        let whole = HealthLineRowView(line: Self.unverified, palette: .listPane) { _ in }.rowHeight(forWidth: width)
        let twoLines = HealthLineRowView(line: cut, palette: .listPane) { _ in }.rowHeight(forWidth: width)
        bench.close()

        // Assert
        #expect(short == ["Syncing history, 82%", "1 more…"])
        #expect(withUnverified == [Self.unverified.text, "1 more…"])
        #expect(whole > twoLines, "whole \(whole), two lines \(twoLines)")
    }

    /// With three lines the second row is "N more…": its plain button lights the pane's hover plate only while the
    /// pointer is over it, shows the hand, takes the first click, and the first row's link stays as it was.
    @Test func moreLightsItsPlateUnderThePointer() throws {
        // Arrange
        let bench = try FooterBench(lines: [Self.loginItems, HealthLine.of(.offline, wording: Self.wording), HealthLine.of(.ownershipBlocked, wording: Self.wording)], order: .exitsFirst)
        let more = try #require(bench.footer.rows.last?.button as? HealthPlateButton)
        let link = try #require(bench.footer.rows.first?.button)
        let rest = try bench.plate(of: more)

        // Act
        bench.move(to: bench.point(in: link))
        let overLink = try bench.plate(of: more)
        bench.move(to: bench.point(in: more))
        let overMore = try bench.plate(of: more)
        let hand = bench.shape(of: more)
        bench.move(to: bench.outside)
        let after = try bench.plate(of: more)
        let hovered = bench.plateColour(.hovered, for: more)
        let appearance = DesignAppearance(more.effectiveAppearance)
        let hoverInk = HealthPlateButton.hoverInk(on: .listPane, in: appearance)
        let pressed = StatusPlateButton.plate(for: .pressed, hover: hoverInk)
        let firstClick = more.acceptsFirstMouse(for: nil)
        bench.close()

        // Assert
        #expect(rest == nil && overLink == nil, "\(String(describing: rest)), \(String(describing: overLink))")
        #expect(FooterBench.same(overMore, hovered) && hovered != nil, "\(String(describing: overMore)) against \(String(describing: hovered))")
        #expect(after == nil)
        #expect(hand == .pointingHand)
        #expect(pressed.alphaComponent > StatusPlateButton.plate(for: .hovered, hover: hoverInk).alphaComponent)
        #expect(firstClick)
    }

    /// A progress update keeps the detail and its focused button mounted until the disclosure leaves.
    @Test func migrationProgressKeepsTheOpenDetailsAndTheirAnchor() throws {
        // Arrange
        let prefix = [Self.loginItems, HealthLine.offline]
        let bench = try FooterBench(lines: prefix + [.migration(fraction: 0.421)], order: .exitsFirst)
        defer { bench.close() }
        let more = try #require(bench.footer.rows.last)
        more.button?.performClick(nil)
        let surface = try #require(bench.footer.detail)
        let popover = try #require(surface.content as? HealthLinesPopoverController)
        let row = try #require(popover.rows.last)
        let firstResponder = bench.window.firstResponder

        // Act
        bench.footer.show(prefix + [.migration(fraction: 0.422)])
        bench.layout()
        let beforeWordChange = row.label.stringValue
        let stayed = bench.footer.detail === surface && bench.window.firstResponder === firstResponder && bench.footer.rows.last === more
        bench.footer.show(prefix + [.migration(fraction: 0.439), Self.unverified])
        bench.layout()
        surface.layoutSubtreeIfNeeded()
        let afterWordChange = row.label.stringValue
        let drew = row.barFillWidth
        let track = row.barTrackWidth
        let retainedProgress = popover.rows.dropFirst(prefix.count).first === row
        let roundedHeight = surface.card.frame.height
        let desiredHeight = popover.rows.map(\.frame.height).reduce(12, +)
        let disclosure = more.button?.title
        bench.footer.show([.offline])

        // Assert
        #expect(stayed && retainedProgress)
        #expect(beforeWordChange == "Updating your messages… 42%" && afterWordChange == "Updating your messages… 43%")
        #expect(drew == track.map { ($0 * 0.439).rounded() })
        #expect(roundedHeight == desiredHeight && disclosure == "3 more…")
        #expect(surface.isClosed && bench.footer.detail == nil)
    }

    /// The foot banner's link in the shell's foot slot: in light it is underlined only while the pointer is over it, in
    /// dark always; it shows the hand and takes the first click; the ✕ shows the hand and its plate under the pointer.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func bannerLinkUnderlinesUnderThePointer(appearance: NSAppearance.Name) throws {
        // Arrange
        let bench = try FooterBench(lines: [], order: .exitsFirst, appearance: appearance)
        let content = try #require(NotificationsBannerContent.of(.notificationsNotAuthorized(.denied)))
        let banner = NotificationsBannerView(content: content) {} close: {}
        bench.shell.footBanner = banner
        bench.layout()
        let dark = appearance == .darkAqua

        // Act
        let rest = banner.link.isUnderlined
        bench.move(to: bench.point(in: banner.link))
        let over = banner.link.isUnderlined
        let linkHand = bench.shape(of: banner.link)
        let closeAtRest = banner.close.isHovered
        bench.move(to: bench.point(in: banner.close))
        let overClose = (banner.close.isHovered, banner.link.isUnderlined, bench.shape(of: banner.close))
        bench.move(to: bench.outside)
        let after = (banner.link.isUnderlined, banner.close.isHovered)
        let firstClick = banner.link.acceptsFirstMouse(for: nil)
        bench.close()

        // Assert
        #expect(rest == dark)
        #expect(over)
        #expect(linkHand == .pointingHand)
        #expect(!closeAtRest && overClose.0 && overClose.1 == dark && overClose.2 == .pointingHand, "\(overClose)")
        #expect(after.0 == dark && !after.1, "kept a look after the pointer left: \(after)")
        #expect(firstClick)
    }

    /// The capsule's button draws the system's focus ring round the capsule's shape, not round a rectangle and not
    /// nowhere, shows the hand over the capsule, and is still the capsule's one element with its label.
    @Test func capsuleTakesTheRingAlongItsShape() throws {
        // Arrange
        let capsule = UnreadMentionsCapsule()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        capsule.setFrameOrigin(CGPoint(x: 40, y: 30))
        window.contentView?.addSubview(capsule)
        capsule.layoutSubtreeIfNeeded()
        let button = try #require(capsule.button as? UnreadMentionsCapsuleButton)

        // Act
        let mask = try Self.mask(of: button)
        let hand = button.pointerHand.shape(at: button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil))
        let ring = (button.focusRingType, button.isTransparent, button.focusRingMaskBounds == button.bounds)
        let label = button.accessibilityLabel()
        window.close()

        // Assert
        #expect(ring.0 == .exterior && !ring.1 && ring.2, "\(ring)")
        #expect(mask.centre && mask.edgeMiddle && !mask.corner, "\(mask)")
        #expect(hand == .pointingHand)
        #expect(label == L10n.a11yUnreadMentionsBelow())
    }

    /// Where the button's focus ring mask fills, drawn 4 times its size: its centre, the middle of its leading edge, and
    /// a point 1 pt in from its top leading corner, outside the capsule's round end.
    static func mask(of button: UnreadMentionsCapsuleButton) throws -> (centre: Bool, edgeMiddle: Bool, corner: Bool) {
        let canvas = CapsuleMaskCanvas(button: button, scale: 4)
        let rep = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        let filled = { (x: Int, y: Int) in (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 }
        return (filled(rep.pixelsWide / 2, rep.pixelsHigh / 2), filled(1, rep.pixelsHigh / 2), filled(4, 4))
    }
}

/// A canvas that draws a capsule button's focus ring mask `scale` times its size, in black.
private final class CapsuleMaskCanvas: NSView {
    let button: UnreadMentionsCapsuleButton
    let scale: CGFloat

    init(button: UnreadMentionsCapsuleButton, scale: CGFloat) {
        self.button = button
        self.scale = scale
        super.init(frame: CGRect(x: 0, y: 0, width: button.bounds.width * scale, height: button.bounds.height * scale))
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let transform = NSAffineTransform()
        transform.scale(by: scale)
        transform.concat()
        NSColor.black.setFill()
        button.drawFocusRingMask()
    }
}

/// The window's shell with the footer as the list pane's bottom accessory, in a window that is never shown.
@MainActor
final class FooterBench {
    let shell: ShellRootController
    let window: NSWindow
    let footer = HealthLinesView(actions: NoFooterActions())
    let pointer: PointerPath

    init(lines: [HealthLine], order: PointerPath.Order, appearance: NSAppearance.Name = .aqua) throws {
        (shell, window) = FieldCoverTests.shell()
        window.appearance = NSAppearance(named: appearance)
        shell.split.listItem.addBottomAlignedAccessoryViewController(StatusLineAccessoryController(footer: footer, initialWidth: MainSplitViewController.listWidth))
        footer.show(lines)
        pointer = PointerPath(window: window, order: order)
        layout()
    }

    /// Lays the window out.
    func layout() {
        shell.view.layoutSubtreeIfNeeded()
        footer.layoutSubtreeIfNeeded()
    }

    /// The middle of `view`, in window coordinates.
    func point(in view: NSView) -> CGPoint {
        view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// A point in the conversation card, away from the footer and the banner.
    var outside: CGPoint {
        CGPoint(x: 900, y: 600)
    }

    /// Moves the pointer to `point` (window coordinates).
    func move(to point: CGPoint) {
        pointer.move(to: point)
    }

    /// The shape `control` decides at its middle, by the window's hit test.
    func shape(of control: NSControl) -> PointerShape? {
        let point = point(in: control)
        switch control {
        case let button as HealthPlateButton: return button.pointerHand.shape(at: point)
        case let button as IconButton: return button.pointerHand.shape(at: point)
        case let button as KeyStopButton: return button.pointerHand.shape(at: point)
        case let button as ContentButton: return button.pointerHand.shape(at: point)
        default: return nil
        }
    }

    /// The plate `button` draws now, nil when it draws none.
    func plate(of button: NSView) throws -> NSColor? {
        guard let colour = button.layer?.backgroundColor, let resolved = NSColor(cgColor: colour), resolved.alphaComponent > 0 else {
            return nil
        }
        return resolved
    }

    /// The list pane's plate in `state`, as `button`'s appearance resolves it.
    func plateColour(_ state: ButtonFaceState, for button: NSView) -> NSColor? {
        let ink = HealthPlateButton.hoverInk(on: .listPane, in: DesignAppearance(button.effectiveAppearance))
        let colour = StatusPlateButton.plate(for: state, hover: ink)
        return NSColor(cgColor: colour.cgColor)
    }

    /// Whether two colours match in sRGB within 1/255 on every channel, alpha included; two nils match.
    static func same(_ one: NSColor?, _ other: NSColor?) -> Bool {
        guard let one = one?.usingColorSpace(.sRGB), let other = other?.usingColorSpace(.sRGB) else {
            return one == nil && other == nil
        }
        let a = [one.redComponent, one.greenComponent, one.blueComponent, one.alphaComponent]
        let b = [other.redComponent, other.greenComponent, other.blueComponent, other.alphaComponent]
        return zip(a, b).allSatisfy { abs($0 - $1) <= 1.0 / 255 }
    }

    func close() {
        window.close()
    }
}

/// Actions that do nothing.
struct NoFooterActions: BannerActions {
    func perform(_ button: BannerButton) {}
}
