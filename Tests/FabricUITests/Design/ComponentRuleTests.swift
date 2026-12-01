import AppKit
import FabricComponents
import FabricPresentation
import FabricProtocol
import FabricUI
import Foundation
import Testing

/// The named checks of C29, C37, C38, C67 and C70 that the production view classes answer on their own (DESIGN.md
/// section 3); the checks that need a list row, the shell, the corpus or a details sheet are carried by the packages
/// CR-W14-57 names.
@Suite
@MainActor
struct ComponentRuleTests {
    /// 3.4.4's rule on a list row's count pill: a room with highlights shows "@" and the highlight count ("99+" above
    /// 99), a room with notifications shows the count alone, and a room that is quietly unread, marked unread, read or
    /// not yet counted shows no pill.
    @Test func countPillShowsHighlightsWithAt() {
        // Arrange
        let cases: [(badge: RoomBadge, hidden: Bool, at: Bool, digits: String)] = [
            (.highlight(.exact(2)), false, true, "2"), (.highlight(.exact(150)), false, true, "99+"), (.notify(.exact(5)), false, false, "5"),
            (.notify(.atLeast(3)), false, false, "3"), (.quiet, true, false, ""), (.markedUnread, true, false, ""), (.none, true, false, ""),
            (.notCounted, true, false, ""),
        ]
        let pill = CountPillView(style: .list(.unselected), count: 0)
        pill.locale = Locale(identifier: "en_US")

        // Act
        let shown = cases.map { sample in
            pill.show(CountMark(sample.badge))
            return (hidden: pill.isHidden, at: !pill.at.isHidden && pill.at.image != nil, digits: pill.label.stringValue)
        }

        // Assert
        for (sample, result) in zip(cases, shown) {
            #expect(result.hidden == sample.hidden, "\(sample.badge)")
            #expect(result.at == sample.at, "\(sample.badge)")
            #expect(result.digits == sample.digits, "\(sample.badge)")
        }
    }

    /// C29's presence source: `online` fills and `unavailable` rings; `offline`, presence never received and a state a
    /// later spec adds draw nothing; the account's own avatar draws its presence only while Show When I'm Online is on;
    /// a guest sees none. Nothing drawn cuts no hole in the avatar.
    @Test func presenceMarkFollowsPresence() {
        // Arrange
        let cases: [(source: PresenceSource, mark: PresenceMark?)] = [
            (.person(.online), .online), (.person(.unavailable), .away), (.person(.offline), nil), (.person(nil), nil),
            (.person(.unknown("busy")), nil), (.ownAccount(.online, .shown), .online), (.ownAccount(.unavailable, .shown), .away),
            (.ownAccount(.online, .hidden), nil), (.guestAccount, nil),
        ]
        let avatar = AvatarView(side: 36, surface: .card)

        // Act
        let marks = cases.map { PresenceMark($0.source) }
        let holes = marks.map { mark in
            avatar.mark = mark.map(AvatarMark.presence) ?? .none
            return avatar.cutOut != nil
        }

        // Assert
        #expect(marks == cases.map(\.mark))
        #expect(holes == cases.map { $0.mark != nil })
    }

    /// A presence change for one person redraws only the mark: the row holding the avatar is laid out no more, the
    /// avatar needs no layout, and its tile keeps the image it had (the monogram is not drawn again).
    @Test func presenceChangeRedrawsOnlyItsMark() {
        // Arrange
        let row = LayoutCountingRow(frame: CGRect(x: 0, y: 0, width: 260, height: 28))
        let avatar = AvatarView(side: 20, surface: .listPane)
        avatar.show(.person("@ava:example.org"))
        avatar.frame.origin = CGPoint(x: 16, y: 4)
        row.addSubview(avatar)
        let window = offscreenWindow()
        window.contentView?.addSubview(row)
        row.layoutSubtreeIfNeeded()
        let settled = !row.needsLayout && !avatar.needsLayout
        row.layouts = 0
        let tileImage = avatar.pictureIdentity

        // Act
        for mark in [AvatarMark.presence(.online), .presence(.away), .none, .presence(.online)] {
            avatar.mark = mark
        }
        row.layoutSubtreeIfNeeded()
        window.close()

        // Assert
        #expect(settled)
        #expect(row.layouts == 0)
        #expect(!row.needsLayout && !avatar.needsLayout)
        #expect(tileImage != nil && avatar.pictureIdentity === tileImage)
    }

    /// Differentiate Without Color needs nothing beyond C29's shapes: the unread dot, the hollow dot and the
    /// invitation dot draw three different shapes, online and away presence cut different shapes into the avatar,
    /// and a mention pill draws "@" where a count pill draws digits alone.
    @Test func differentiateWithoutColorHasShapes() throws {
        // Arrange
        let dots = [ListDot.unread, .hollow, .invitation].map { UnreadDotView(kind: .list($0, on: .unselected)) }
        let presences = [PresenceMark.online, .away].map { state -> AvatarView in
            let avatar = AvatarView(side: 36, surface: .card)
            avatar.show(.person("@ava:example.org"))
            avatar.mark = .presence(state)
            return avatar
        }
        let count = CountPillView(style: .list(.unselected), count: 2), mention = CountPillView(style: .list(.unselected), count: 2, isMention: true)

        // Act
        let dotShapes = try dots.map { try ShapeMask(of: $0) }
        let presenceShapes = try presences.map { try ShapeMask(of: $0) }

        // Assert
        #expect(Set(dotShapes).count == 3)
        #expect(presenceShapes[0] != presenceShapes[1])
        #expect(!mention.at.isHidden && mention.at.image != nil && !mention.label.stringValue.isEmpty)
        #expect(count.at.isHidden && count.label.stringValue == "2")
    }

    /// C37's anatomy at 640 pt: a 12 pt continuous corner; 12 pt top, 14 pt leading, 12 pt trailing (36 pt with a
    /// close button) and 12 pt bottom; the glyph's ink centred in its 20 pt column with its top on the title's cap
    /// height; the text column 12 pt after it; the title 13 pt Bold and the body 13 pt; Slack's outlined buttons, never
    /// the system's push bezel: 28 pt tall, radius 6, a 1 pt edge, the title in 13 pt Lato Bold, 8 pt apart, trailing,
    /// with no key equivalent; the close button a 20 pt cell centred on the action row.
    @Test func bannerGeometryMatchesSpec() throws {
        // Arrange
        let text = BannerText(title: "Your Session Ended", body: "Sign in again to keep receiving messages on this Mac.")
        let actions = [StateAction(title: "Not Now") {}, StateAction(title: "Sign In Again") {}]
        let plain = BannerCardView(kind: .warning, text: text, actions: actions, close: nil, appearance: .light)
        let closable = BannerCardView(kind: .info, text: text, actions: actions, close: StateAction(title: "Close") {}, appearance: .light)

        // Act
        let heights = [plain, closable].map { $0.height(forWidth: 640) }

        // Assert
        for (banner, height) in zip([plain, closable], heights) {
            let trailing: CGFloat = banner.closeButton == nil ? 12 : 36
            #expect(banner.layer?.cornerRadius == 12 && banner.layer?.cornerCurve == .continuous)
            #expect(banner.titleLabel.frame.minX == 14 + 20 + 12 && banner.titleLabel.frame.minY == 12, "\(banner.titleLabel.frame)")
            #expect(firstFont(of: banner.titleLabel)?.pointSize == 13 && firstFont(of: banner.titleLabel)?.fontDescriptor.symbolicTraits.contains(.bold) == true)
            #expect(firstFont(of: banner.bodyLabel)?.pointSize == 13 && banner.bodyLabel.frame.minX == banner.titleLabel.frame.minX)
            let bottom = ([banner.bodyLabel.frame.maxY] + banner.buttons.map(\.frame.maxY)).max() ?? 0
            #expect(abs(height - (bottom + 12)) <= 0.5, "height \(height), content bottom \(bottom)")
            #expect(banner.buttons.last?.frame.maxX == 640 - trailing, "\(banner.buttons.map(\.frame))")
            #expect(banner.buttons.count == 2 && banner.buttons[1].frame.minX - banner.buttons[0].frame.maxX == 8)
            #expect(banner.buttons.allSatisfy { $0.keyEquivalent.isEmpty && !$0.isBordered && $0.style == .outlined && $0.frame.height == 28 })
            #expect(banner.buttons.allSatisfy { $0.titleFont.fontName == "Lato-Bold" && $0.titleFont.pointSize == 13 }, "\(banner.buttons.map(\.titleFont))")
            #expect(banner.buttons.allSatisfy { $0.layer?.cornerRadius == 6 && $0.style.hasEdge })
            let image = try #require(banner.glyph.image)
            let ink = try #require(SymbolInk.bounds(of: image))
            let inkMidX = banner.glyph.frame.minX + ink.midX
            let inkTop = banner.glyph.frame.minY + (image.size.height - ink.maxY)
            let capTop = banner.titleLabel.frame.minY + banner.titleLabel.firstBaselineOffsetFromTop - NSFont.boldSystemFont(ofSize: 13).capHeight
            #expect(abs(inkMidX - (14 + 10)) <= 0.5, "glyph ink centre \(inkMidX)")
            #expect(abs(inkTop - capTop) <= 0.5, "glyph ink top \(inkTop), cap top \(capTop)")
        }
        let close = try #require(closable.closeButton)
        #expect(close.frame.minX == 640 - 8 - 20 && close.frame.size == CGSize(width: 20, height: 20))
        #expect(close.frame.midY == closable.buttons.last?.frame.midY)
    }

    /// The conversation card's banner announces its title once at high priority when first shown, and never again
    /// for that card: not when it lays out, not when the appearance changes, not when it is moved to another window.
    @Test func bannerIsAnnouncedOnce() {
        // Arrange
        let poster = RecordingPoster()
        let text = BannerText(title: "Your Session Ended", body: "Sign in again to keep receiving messages on this Mac.")
        let spoken = BannerCardView(kind: .warning, text: text, actions: [], close: nil, appearance: .light, announcement: .onceWhenShown(poster))
        let windows = [offscreenWindow(), offscreenWindow()]
        let before = poster.announcements

        // Act
        windows[0].contentView?.addSubview(spoken)
        _ = spoken.height(forWidth: 640)
        windows[0].appearance = NSAppearance(named: .darkAqua)
        spoken.removeFromSuperview()
        windows[1].contentView?.addSubview(spoken)
        windows.forEach { $0.close() }

        // Assert
        #expect(before.isEmpty)
        #expect(poster.announcements == ["Your Session Ended"])
    }

    /// 2.8's encryption rule over C38's gallery: no list state or full page shows `lock` or a padlock variant, and the
    /// locked list and the locked pages show `person.crop.circle.badge.exclamationmark` (W14.17's `SymbolAudit` runs
    /// the rule over every render of the matrix).
    @Test func encryptionNeverUsesThePadlockInTheStateGallery() {
        // Arrange
        let appearances: [DesignAppearance] = [.light, .dark]

        // Act
        let symbols = appearances.map { appearance in
            ComponentGallery.cells(of: .states, appearance: appearance, options: GalleryRenderer.options(for: appearance)).map { cell in
                (state: cell.state, symbols: StateSymbols.of(cell.view))
            }
        }

        // Assert
        for cells in symbols {
            let all = cells.flatMap(\.symbols)
            #expect(!all.isEmpty)
            #expect(!all.contains { $0.rawValue == "lock" || $0.rawValue.hasPrefix("lock.") }, "\(all)")
            for locked in ["list-locked", "full-locked", "full-locked-support"] {
                #expect(cells.first { $0.state == locked }?.symbols == [.personCropCircleBadgeExclamationmark], "\(locked)")
            }
        }
    }

    /// C67's anatomy: the header's title in 22 pt Bold at the 24 pt padding, the 20 pt close cell at the top trailing
    /// corner inside the padding, sending `cancelOperation:` on Escape, the body in 13 pt `metaText` under the title;
    /// the outlined button 28 pt at radius 6 with 12 pt padding, the small one 22 pt at radius 5 with 8 pt, the green
    /// one Return's default and the destructive one never the default; the content card at radius 12 with rows of at
    /// least 44 pt and hairlines inset 16 pt; and the three sheet widths.
    @Test func sheetAnatomyMatchesSpec() {
        // Arrange
        let header = SheetHeaderView(title: "Create a Room", body: "Rooms people can find in the directory.", closeLabel: "Close", appearance: .light)
        header.setFrameSize(NSSize(width: 520, height: 160))
        let buttons = [ContentButtonStyle.outlined, .smallOutlined, .green, .destructive].map { ContentButton(title: "Try Again", style: $0) }
        let card = ContentCardView(
            rows: [.labelValue(label: "Topic", value: "Weekly design review", edit: "Edit"), .staticValue(title: "Local time", value: "4:12 PM"), .action(title: "Leave", isDestructive: true)],
            width: 420, appearance: .light)

        // Act
        header.layout()
        card.layout()

        // Assert
        #expect(header.titleLabel.frame.origin == CGPoint(x: 24, y: 24), "\(header.titleLabel.frame)")
        #expect(firstFont(of: header.titleLabel)?.pointSize == 22 && firstFont(of: header.titleLabel)?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        #expect(header.close.frame.maxX == 520 - 24 && header.close.frame.size == CGSize(width: 20, height: 20) && header.close.frame.minY >= 24)
        #expect(header.close.action == #selector(NSResponder.cancelOperation(_:)) && header.close.keyEquivalent == "\u{1b}")
        let body = header.bodyLabel
        #expect(body?.frame.minX == 24 && body.flatMap(firstFont(of:))?.pointSize == 13 && (body?.frame.minY ?? 0) > header.titleLabel.frame.maxY)
        #expect(buttons.map(\.frame.height) == [28, 22, 28, 28])
        #expect(buttons.map { $0.layer?.cornerRadius ?? 0 } == [6, 5, 6, 6])
        let titleWidths = buttons.map { $0.attributedTitle.size().width }
        #expect(abs(buttons[0].frame.width - (titleWidths[0] + 24)) <= 1 && abs(buttons[1].frame.width - (titleWidths[1] + 16)) <= 1)
        #expect(buttons[2].keyEquivalent == "\r" && buttons[3].keyEquivalent.isEmpty)
        #expect(card.layer?.cornerRadius == 12 && card.rowViews.allSatisfy { $0.frame.height >= 44 })
        let hairlines = (card.layer?.sublayers ?? []).filter { $0.frame.height == 1 && $0.frame.minX == 16 && $0.frame.width == 420 - 32 }
        #expect(hairlines.count == 2)
        #expect(MetricToken.sheetWidth.numbers == [420, 520, 640])
    }

    /// Only C70's listed actions make a toast, each with its words and symbol: Copy Link and Copy Link to Conversation
    /// ("Link copied", `link`), a code block's copy button ("Code copied", `doc.on.doc`) and Forward… ("Forwarded to" the
    /// destination, `arrowshape.turn.up.right`), withdrawal of a join request and a declined invitation (`checkmark`).
    /// `ToastAction.of(_:)` lists these without a default.
    @Test func toastsOnlyForTheListedActions() {
        // Arrange
        let toasts: [Toast] = [.linkCopied, .codeCopied, .forwarded(destination: "design-review"), .joinRequestWithdrawn, .invitationDeclined]

        // Act
        let shown = toasts.map { (action: ToastAction.of($0), text: $0.text, symbol: $0.symbol) }

        // Assert
        #expect(shown.map(\.action) == [.copyLink, .copyCode, .forward, .withdrawRequest, .declineInvitation])
        #expect(shown.map(\.text) == ["Link copied", "Code copied", "Forwarded to \u{2068}design-review\u{2069}", "Join request withdrawn", "Invitation declined"])
        #expect(shown.map(\.symbol) == [.link, .docOnDoc, .arrowshapeTurnUpRight, .checkmark, .checkmark])
    }

    /// A toast carries no button and takes no focus, on glass and in its opaque form under Reduce Transparency.
    @Test func toastNeverCarriesAButton() {
        // Arrange
        let toasts: [Toast] = [.linkCopied, .codeCopied, .forwarded(destination: "design-review"), .joinRequestWithdrawn, .invitationDeclined]

        // Act
        let views = toasts.flatMap { toast in
            TransparencySetting.allCases.map { ToastView(toast, text: toast.text, transparency: $0, appearance: .light) }
        }

        // Assert
        for view in views {
            #expect(!StateSymbols.descendants(of: view).contains { $0 is NSButton }, "\(view.toast)")
            #expect(!view.acceptsFirstResponder)
        }
    }
}

/// The actions C70 lists, one per toast.
enum ToastAction: Equatable {
    /// Copy Link and Copy Link to Conversation.
    case copyLink
    /// A code block's copy button.
    case copyCode
    /// Forward… to another conversation.
    case forward
    /// A join request was successfully withdrawn.
    case withdrawRequest
    /// The server took a declined invitation.
    case declineInvitation

    /// The action behind `toast`; exhaustive, so a new toast case must be named here.
    static func of(_ toast: Toast) -> ToastAction {
        switch toast {
        case .linkCopied: .copyLink
        case .codeCopied: .copyCode
        case .forwarded: .forward
        case .joinRequestWithdrawn: .withdrawRequest
        case .invitationDeclined: .declineInvitation
        }
    }
}

/// The font of a label's first character, where its attributed string sets it, else the label's font.
@MainActor
func firstFont(of label: NSTextField) -> NSFont? {
    let text = label.attributedStringValue
    guard text.length > 0 else {
        return label.font
    }
    return text.fontAttributes(in: NSRange(location: 0, length: 1))[.font] as? NSFont ?? label.font
}

/// A row stand-in that counts its layout passes.
final class LayoutCountingRow: NSView {
    /// Layout passes since the count was last reset.
    var layouts = 0

    /// Counts the pass.
    override func layout() {
        super.layout()
        layouts += 1
    }
}

/// A borderless window that is never ordered in.
@MainActor
func offscreenWindow() -> NSWindow {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    return window
}

/// The symbols C38's state views show.
@MainActor
enum StateSymbols {
    /// The symbols of every list state and full page in `view`'s tree.
    static func of(_ view: NSView) -> [SymbolName] {
        descendants(of: view).compactMap { view in
            switch view {
            case let list as ListStateView: list.symbol
            case let page as FullPageStateView: page.kind.symbol
            default: nil
            }
        }
    }

    /// `view` and every view under it.
    static func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants(of:))
    }
}

/// Which pixels of a view's drawing are more than half opaque: its shape, whatever its colours.
struct ShapeMask: Hashable {
    /// One flag per pixel, row by row.
    let opaque: [Bool]

    /// The shape of `view` at its own size, drawn at scale 2 in a window that is never shown.
    @MainActor
    init(of view: NSView) throws {
        let window = offscreenWindow()
        window.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        defer { window.close() }
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: view))
        opaque = (0..<grid.height).flatMap { y in (0..<grid.width).map { x in grid[x: x, y: y].alpha > 0.5 } }
    }
}
