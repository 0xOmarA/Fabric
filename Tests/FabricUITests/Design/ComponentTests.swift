import AppKit
import FabricComponents
import FabricPresentation
import FabricUI
import Foundation
import Testing

/// The components W14.16 builds (DESIGN.md C28 to C70 and 3.0's inline error line), over the production view classes.
@MainActor
@Suite
struct ComponentTests {
    /// C28's table: 3.5 at 14, 4 at 16, 4.5 at 18, 5 at 20, 6 at 24, 7 at 28, 7.5 at 32, 8 at 36, 9 at 40, 12 at 72, 14
    /// at 96, other sizes between their neighbours rounded to 0.5; an avatar view takes its side's radius and is a
    /// rounded square, never a circle; the presence dot follows its table, Slack's 5.5 on the sidebar's 16 pt avatars and
    /// none below.
    @Test func avatarRadiusFollowsTheTable() {
        // Arrange
        let sides: [CGFloat] = [14, 16, 18, 20, 24, 28, 32, 36, 40, 72, 96, 29, 56]

        // Act
        let radii = sides.map(FabricMetric.avatarRadius(side:))
        let dots = [14, 16, 18, 20, 24, 28, 32, 36, 40, 72, 96].map { FabricMetric.presenceDot(side: CGFloat($0)) }
        let view = AvatarView(side: 36, surface: .card)

        // Assert
        #expect(radii == [3.5, 4, 4.5, 5, 6, 7, 7.5, 8, 9, 12, 14, 7, 10.5])
        #expect(dots == [nil, 5.5, 7, 8, 9, 10, 11, 12, 13, 18, 22])
        #expect(view.cornerRadius == 8 && view.cornerRadius < view.side / 2)
    }

    /// A presence mark and a corner badge are cut out of the avatar under them: rendered over the list pane, a selected
    /// pill, a card and the field, the gap pixels between the mark and the tile equal the surface behind within ΔE 1,
    /// and an avatar with no mark has no hole.
    @Test(arguments: GalleryBackground.allCases)
    func cutOutsShowTheSurfaceBehind(on background: GalleryBackground) throws {
        // Arrange
        let surfaceColour = background.colour(in: .dark)
        let host = SurfaceHost(colour: surfaceColour, size: CGSize(width: 60, height: 60))
        let avatar = AvatarView(side: 36, surface: background.avatarSurface)
        avatar.show(.person("@ava:example.org"))
        avatar.mark = .presence(.online)
        avatar.frame.origin = CGPoint(x: 12, y: 12)
        host.addSubview(avatar)
        host.appearance = NSAppearance(named: .darkAqua)

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: host))
        let dot = try #require(avatar.presenceFrame)
        let cut = FabricMetric.cutOutWidth(side: 36)
        let centre = CGPoint(x: 12 + dot.midX, y: 60 - (12 + dot.midY))
        let toward = CGPoint(x: -1 / 2.squareRoot(), y: -1 / 2.squareRoot())
        let distance = dot.width / 2 + cut / 2
        let gap = CGPoint(x: centre.x + toward.x * distance, y: centre.y + toward.y * distance)
        let plain = AvatarView(side: 36, surface: background.avatarSurface)

        // Assert
        #expect(Double(grid.colour(atPoint: gap).deltaE(to: surfaceColour)) <= 1, "\(String(grid.colour(atPoint: gap).hex, radix: 16))")
        #expect(plain.cutOut == nil)
    }

    /// C29: 1 to 99 in the locale's digits and "99+" above, nothing at 0 (en_US, de_DE, ar_EG).
    @Test func countFormatCapsAt99() {
        // Arrange
        let counts = [0, 1, 9, 10, 99, 100, 5_000]

        // Act
        let english = counts.map { CountFormat.badge($0, locale: Locale(identifier: "en_US")) }
        let german = counts.map { CountFormat.badge($0, locale: Locale(identifier: "de_DE")) }
        let arabic = counts.map { CountFormat.badge($0, locale: Locale(identifier: "ar_EG")) }

        // Assert
        #expect(english == [nil, "1", "9", "10", "99", "99+", "99+"])
        #expect(german == [nil, "1", "9", "10", "99", "99+", "99+"])
        #expect(arabic == [nil, "١", "٩", "١٠", "٩٩", "٩٩+", "٩٩+"])
    }

    /// C29's geometry: a list pill 18 pt high and, even for one digit, Slack's 25 pt capsule rather than a circle (one,
    /// two and three characters and "99+"), at small and large sizes the same 1.4 to 1; a rail badge 17 pt, each dot its
    /// size, and the presence dot's centre 0.3 of its diameter inside the corner.
    @Test func markGeometryMatchesSpec() {
        // Arrange
        let pills = [1, 12, 140].map { CountPillView(style: .list(.unselected), count: $0) }

        // Act
        let heights = pills.map(\.frame.height)
        let widths = pills.map(\.frame.width)
        let sized = [ListSize.small, .large].map { CountPillView(style: .list(.unselected), count: 1, listSize: $0).frame.size }
        let rail = CountPillView(style: .rail, count: 7)
        let dots = DotKind.allCases.map { UnreadDotView(kind: $0).frame.size.width }
        let avatar = AvatarView(side: 36, surface: .card)
        let presence = avatar.presenceFrame ?? .zero

        // Assert
        #expect(heights == [18, 18, 18])
        #expect(widths[0] == 25 && widths[1] > 25 && widths[2] > widths[1], "\(widths)")
        #expect(sized == [NSSize(width: 22, height: 16), NSSize(width: 28, height: 20)], "\(sized)")
        #expect(rail.frame.height == 17 && rail.frame.width >= 17)
        #expect(dots == [6, 6, 6, 6, 6, 6, 8, 8, 8, 8, 8, 8, 10, 6])
        #expect(abs(presence.midX - (36 - 0.3 * 12)) < 0.01 && abs(presence.midY - 0.3 * 12) < 0.01 && presence.width == 12)
    }

    /// On the selected row the pill inverts: its fill is `listSelectedText` and its digits `listSelected`, the icon-only
    /// `@` mark as well; every list dot takes `listSelectedText` (the receded pair while the window is not key) and
    /// keeps its own shape and size, so the hollow dot stays a ring; the not-delivered glyph's dark value matches.
    @Test func selectedRowMarksTakeTheSelectedPair() {
        // Arrange
        let pills = [CountPillStyle.list(.selected), .iconOnly(.selected), .list(.selectedInactive), .iconOnly(.selectedInactive)]

        // Act
        let roles = pills.map { CountPillView(style: $0, count: 4, isMention: true).roles }
        let selected = ListDot.allCases.map { DotKind.list($0, on: .selected) }
        let receded = ListDot.allCases.map { DotKind.list($0, on: .selectedInactive) }
        let plain = ListDot.allCases.map { DotKind.list($0, on: .unselected) }

        // Assert
        #expect(roles.map(\.fill) == [.listSelectedText, .listSelectedText, .listSelectedInactiveText, .listSelectedInactiveText])
        #expect(roles.map(\.ink) == [.listSelected, .listSelected, .listWashOpaque, .listWashOpaque])
        #expect(selected.allSatisfy { $0.role == .theme(.listSelectedText) })
        #expect(receded.allSatisfy { $0.role == .theme(.listSelectedInactiveText) })
        #expect(selected.map(\.diameter) == plain.map(\.diameter) && receded.map(\.diameter) == plain.map(\.diameter))
        #expect(selected.map(\.isHollow) == [false, true, false, false] && receded.map(\.isHollow) == [false, true, false, false])
        #expect(FabricTheme.aubergine.colours.listFailureOnSelected.dark == FabricTheme.aubergine.colours.listSelectedText.dark)
    }

    /// A banner's buttons sit beside the text from 560 pt and under it below, and none takes Return: a banner never
    /// takes Return from the composer.
    @Test func bannerButtonsMoveUnderTheTextWhenNarrowAndNeverTakeReturn() {
        // Arrange
        let banner = BannerCardView(
            kind: .warning, text: BannerText(title: "Your session ended", body: "Your messages and keys stay on this Mac."),
            actions: [StateAction(title: "Sign In Again") {}], close: nil, appearance: .light)

        // Act
        banner.setFrameSize(NSSize(width: 560, height: 80))
        banner.layoutSubtreeIfNeeded()
        let wide = banner.buttonsUnderText
        banner.setFrameSize(NSSize(width: 559, height: 80))
        banner.layoutSubtreeIfNeeded()
        let narrow = banner.buttonsUnderText

        // Assert
        #expect(!wide && narrow)
        #expect(banner.buttons.allSatisfy { $0.keyEquivalent.isEmpty })
    }

    /// A local notice's buttons have no key equivalent, so an inline notice never takes Return from the composer.
    @Test func localNoticeNeverTakesReturn() {
        // Arrange
        let actions = [StateAction(title: "Not Now") {}, StateAction(title: "Verify Ava Chen…") {}]

        // Act
        let band = LocalNoticeBandView(notice: .identityChange, sentence: "Ava Chen's identity changed", detail: nil, actions: actions, appearance: .light)

        // Assert
        #expect(band.buttons.count == 2)
        #expect(band.buttons.allSatisfy { $0.keyEquivalent.isEmpty })
    }

    /// C38: a card text state holds no image view; the full page exists only for a locked account and a store that
    /// cannot open; skeletons carry no animation and expose one "Loading" element.
    @Test func cardStatesAreTextOnlyAndSkeletonsNeverAnimate() {
        // Arrange
        let state = TextStateView(title: "No Results", body: "Check the spelling or try a new search.", appearance: .light)
        let skeleton = SkeletonView(shapes: SkeletonView.rows(count: 3, block: 36, width: 300), surface: .card, label: "Loading", frame: CGRect(x: 0, y: 0, width: 300, height: 170))

        // Act
        let images = Self.descendants(of: state).filter { $0 is NSImageView }
        let keys = skeleton.shapeLayers.flatMap { $0.animationKeys() ?? [] }

        // Assert
        #expect(images.isEmpty)
        #expect(FullPageKind.allCases == [.lockedAccount, .storeUnavailable])
        #expect(keys.isEmpty)
        #expect(skeleton.shapeLayers.count == 9)
        #expect(skeleton.accessibilityLabel() == "Loading")
    }

    /// C67: the green button is the default (Return) and the sheet header's close cell cancels as Escape does; a
    /// static value row is one static-text element outside the key-view loop.
    @Test func returnTriggersThePrimaryEscapeCancelsAndStaticRowsAreOneElement() {
        // Arrange
        let green = ContentButton(title: "Create", style: .green)
        let outlined = ContentButton(title: "Cancel", style: .outlined)
        let header = SheetHeaderView(title: "Create a Room", body: nil, closeLabel: "Close", appearance: .light)

        // Act
        let card = ContentCardView(rows: [.staticValue(title: "Local time", value: "4:12 PM")], width: 420, appearance: .light)
        let row = card.rowViews[0]

        // Assert
        #expect(green.keyEquivalent == "\r" && outlined.keyEquivalent.isEmpty)
        #expect(header.close.action == #selector(NSResponder.cancelOperation(_:)) && header.close.keyEquivalent == "\u{1b}")
        #expect(row.isAccessibilityElement() && row.accessibilityRole() == .staticText && row.accessibilityLabel() == "Local time, 4:12 PM")
        #expect(!row.canBecomeKeyView && row.subviews.allSatisfy { !$0.isAccessibilityElement() })
    }

    /// C65: destructive items move to a last group in `destructive`; images show in the message and header menus and
    /// keep the macOS 27 default elsewhere; section headers are headers.
    @Test func destructiveItemsAreLastAndRedAndImagesOnlyInTheirMenus() throws {
        // Arrange
        let groups = [
            FabricMenu.Group(header: "Reactions", items: [FabricMenu.Item(title: "Add Reaction…", symbol: .fabricFaceSmilingBadgePlus, action: nil)]),
            FabricMenu.Group(items: [
                FabricMenu.Item(title: "Remove…", symbol: .trash, isDestructive: true, action: nil), FabricMenu.Item(title: "Reply", symbol: .arrowshapeTurnUpLeft, action: nil),
            ]),
        ]

        // Act
        let message = FabricMenu.menu(.message, groups: groups)
        let other = FabricMenu.menu(.other, groups: groups)
        let last = try #require(message.items.last)

        // Assert
        #expect(message.items.map(\.title) == ["Reactions", "Add Reaction…", "", "Reply", "", "Remove…"])
        #expect(message.items.first?.isSectionHeader == true)
        #expect(last.title == "Remove…")
        let colour = last.attributedTitle.flatMap(Self.foreground)
        #expect(colour == FabricColor.color(.destructive))
        if #available(macOS 27.0, *) {
            #expect(message.items.filter { !$0.isSeparatorItem && !$0.isSectionHeader }.allSatisfy { $0.preferredImageVisibility == .visible })
            #expect(other.items.filter { !$0.isSeparatorItem && !$0.isSectionHeader }.allSatisfy { $0.preferredImageVisibility != .visible })
        }
    }

    /// C70: a new toast replaces the one showing, each is announced once with its words, it carries no button and is
    /// not focusable, and it leaves when the injected clock's departure fires.
    @Test func toastReplacesThePreviousOneAndIsAnnounced() {
        // Arrange
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        var announced: [String] = []
        var departures: [() -> Void] = []
        let presenter = ToastPresenter(
            host: host, words: { toast in
                switch toast {
                case .linkCopied: "Link copied"
                case .codeCopied: "Code copied"
                case .forwarded(let destination): "Forwarded to \(destination)"
                case .joinRequestWithdrawn: "Join request withdrawn"
                case .invitationDeclined: "Invitation declined"
                }
            }, schedule: { _, fire in departures.append(fire); return ToastDeparture {} }, announce: { announced.append($0) })

        // Act
        presenter.show(.linkCopied, bottomInset: 60, options: .standard)
        let first = presenter.showing
        presenter.show(.codeCopied, bottomInset: 60, options: .standard)
        let toasts = host.subviews.compactMap { $0 as? ToastView }
        let buttons = toasts.flatMap { Self.descendants(of: $0).filter { $0 is NSButton } }
        departures.last?()
        let afterDeparture = presenter.showing

        // Assert
        #expect(first?.isDescendant(of: host) == false)
        #expect(toasts.count == 1 && toasts.first?.toast == .codeCopied)
        #expect(announced == ["Link copied", "Code copied"])
        #expect(buttons.isEmpty)
        #expect(toasts.first?.acceptsFirstResponder == false)
        #expect(afterDeparture == nil)
    }

    /// The inline error line is never red: its triangle and sentence are `metaText`; Try Again sits beside the sentence
    /// when both fit and under it otherwise.
    @Test func inlineErrorLineIsNeverRed() {
        // Arrange
        let line = makeInlineRetryNotice(sentence: "Fabric couldn't load the members.", retry: StateAction(title: "Try Again") {}, appearance: .light)
        let meta = FabricColor.resolved(.metaText, in: .light)

        // Act
        line.setFrameSize(NSSize(width: 420, height: 40))
        line.layoutSubtreeIfNeeded()
        let wide = line.retryBesideSentence
        line.setFrameSize(NSSize(width: 200, height: 60))
        line.layoutSubtreeIfNeeded()
        let narrow = line.retryBesideSentence
        let ink = Self.foreground(of: line.sentence.attributedStringValue)
        let glyph = line.glyph.contentTintColor

        // Assert
        #expect(wide && !narrow)
        #expect(ink.map { FabricColor.components(of: $0, in: .light) } == meta)
        #expect(glyph.map { FabricColor.components(of: $0, in: .light) } == meta)
    }

    /// The inline retry's title shares the message baseline and the entire button stays inside the line.
    @Test func inlineRetryAlignsWithTheSentenceBaseline() throws {
        // Arrange
        let line = makeInlineRetryNotice(sentence: "The list could not load.", retry: StateAction(title: "Try Again") {}, appearance: .light)
        line.setFrameSize(NSSize(width: 420, height: 40))

        // Act
        line.layout()
        let button = try #require(line.retry)
        let title = try #require(button.cell).titleRect(forBounds: button.bounds)
        let titleTop = button.isFlipped ? title.minY : button.bounds.maxY - title.maxY
        let actionBaseline = button.frame.minY + titleTop + button.firstBaselineOffsetFromTop
        let sentenceBaseline = line.sentence.frame.minY + line.sentence.firstBaselineOffsetFromTop

        // Assert
        #expect(line.retryBesideSentence)
        #expect(abs(sentenceBaseline - actionBaseline) <= 0.5)
        #expect(abs(line.glyph.frame.maxY - sentenceBaseline) <= 0.5)
        #expect(button.frame.minY >= 0 && line.contentHeight >= button.frame.maxY)
    }

    /// The inline error line and a Settings field's entry error draw Slack's 12 × 10 pt field error triangle, the sign-in
    /// pages' own (`RefusalTriangle`), standing on the sentence's baseline, never the taller SF Symbol at 13 pt (C69).
    @Test func inlineErrorLinesDrawSlacksTriangle() {
        // Arrange
        let line = makeInlineRetryNotice(sentence: "Fabric couldn't load the members.", retry: nil, appearance: .light)

        // Act
        line.setFrameSize(NSSize(width: 420, height: 40))
        line.layoutSubtreeIfNeeded()
        let glyph = line.glyph.frame
        let baseline = line.sentence.frame.minY + line.sentence.firstBaselineOffsetFromTop

        // Assert
        #expect(line.glyph.image?.size == RefusalTriangle.size)
        #expect(glyph.size == RefusalTriangle.size && abs(glyph.maxY - baseline) <= 0.5, "\(glyph) on \(baseline)")
    }

    /// C62's floating jumps say where they go: the capsule's words, tooltip and VoiceOver label read "1 New Message"
    /// for one and "12 New Messages" after an update to twelve, it widens to fit the longer words and stays a 28 pt
    /// capsule, its button takes keyboard focus without a bezel; Go Up and the mention jump read "Go Up" and
    /// "Jump to Mention".
    @Test func floatingJumpsNameTheirTargetsAndTheCapsuleGrowsWithItsCount() {
        // Arrange
        let capsule = NewMessagesCapsule(count: 1)
        let one = JumpReading(capsule)

        // Act
        capsule.update(count: 12)
        let twelve = JumpReading(capsule)

        // Assert
        #expect(one == JumpReading(label: "1 New Message", title: "1 New Message", toolTip: "1 New Message", width: one.width))
        #expect(twelve == JumpReading(label: "12 New Messages", title: "12 New Messages", toolTip: "12 New Messages", width: twelve.width))
        #expect(twelve.width > one.width + 5, "\(one.width) to \(twelve.width)")
        #expect(capsule.frame.height == FabricMetric[.jumpPill] && capsule.cornerRadius == capsule.frame.height / 2)
        #expect(!capsule.button.isBordered && !capsule.button.refusesFirstResponder)
        #expect(FloatingJump.goUp.label == "Go Up")
        #expect(FloatingJump.mention.label == "Jump to Mention")
        #expect(FloatingJump.newMessages(count: 3).label == "3 New Messages")
    }

    /// The new-messages capsule holds its words and arrow inside the glass with the same padding on both sides, for one
    /// and for twelve messages and right to left: nothing reaches the rim.
    @Test func newMessagesCapsuleKeepsItsContentInsideEvenPadding() {
        // Arrange
        let capsules = [NewMessagesCapsule(count: 1), NewMessagesCapsule(count: 12), NewMessagesCapsule(count: 12)]
        capsules[2].contentView?.userInterfaceLayoutDirection = .rightToLeft

        // Act
        for capsule in capsules {
            capsule.layoutSubtreeIfNeeded()
        }

        // Assert
        for (index, capsule) in capsules.enumerated() {
            let ink = capsule.title.frame.insetBy(dx: TextFieldPadding.horizontal, dy: 0).union(capsule.arrow.frame)
            let leading = ink.minX - capsule.bounds.minX, trailing = capsule.bounds.maxX - ink.maxX
            #expect(capsule.title.frame.width >= capsule.title.fittingSize.width, "\(index)")
            #expect(abs(leading - trailing) <= 1 && min(leading, trailing) >= NewMessagesCapsule.padding - 0.5, "\(index): \(leading) \(trailing)")
            #expect(capsule.title.frame.intersection(capsule.arrow.frame).isEmpty, "\(index)")
            #expect(capsule.button.frame == capsule.bounds, "\(index)")
            #expect(capsule.frame.height == 28, "\(index)")
        }
        #expect(capsules[1].arrow.frame.minX > capsules[1].title.frame.maxX)
        #expect(capsules[2].arrow.frame.maxX < capsules[2].title.frame.minX)
    }

    /// The capsule's arrow is 2.8's 12 pt semibold `arrow.down` beside the 13 pt semibold `jumpPill` label (C62), drawn
    /// at its image size and tinted as the words.
    @Test func newMessagesArrowMatchesItsWords() throws {
        // Arrange
        let capsule = NewMessagesCapsule(count: 12)

        // Act
        capsule.layoutSubtreeIfNeeded()
        let image = try #require(capsule.arrow.image)
        let font = try #require(capsule.title.font)

        // Assert
        #expect(font.pointSize == 13 && font == FabricFont.font(.jumpPill))
        #expect(NewMessagesCapsule.arrowSymbol == SymbolUse(.arrowDown, 12, .semibold))
        #expect(capsule.arrow.frame.size == image.size)
        #expect(capsule.arrow.contentTintColor == capsule.title.textColor)
    }

    /// The process's shared source is the system source over `NSWorkspace.shared`: it reads the Mac's settings and
    /// refuses injected values, which only a fixed source takes.
    @Test func sharedDisplayOptionsFollowTheSystem() {
        // Arrange
        let shared = DisplayOptionsSource.shared

        // Act
        let reading = shared.options
        shared.set(DisplayOptions(transparency: .reduced, contrast: .increased, motion: .reduced, differentiation: .withoutColour))

        // Assert
        #expect(reading == DisplayOptions.reading(NSWorkspace.shared))
        #expect(shared.options == reading)
    }

    /// Renders draw label roles on glass at full opacity (DESIGN.md 5.4): the new-messages capsule's words, in
    /// `glassLabel` (#DCDCDC at the role's alpha offscreen), draw white in dark, while the live label keeps the role.
    @Test func glassLabelsDrawOpaqueInRenders() throws {
        // Arrange
        let backdrop = SurfaceHost(colour: SRGBValue(hex: 0x000000), size: CGSize(width: 200, height: 60))
        let capsule = NewMessagesCapsule(count: 12)
        capsule.frame.origin = CGPoint(x: 10, y: 16)
        backdrop.addSubview(capsule)
        let window = NSWindow(contentRect: backdrop.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = DesignAppearance.dark.appearance
        window.contentView = backdrop
        window.layoutIfNeeded()
        backdrop.layoutSubtreeIfNeeded()
        let liveColour = capsule.title.textColor

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: backdrop))
        let title = capsule.convert(capsule.title.frame, to: backdrop)
        var brightest = SRGBValue(red: 0, green: 0, blue: 0)
        for y in stride(from: backdrop.bounds.height - title.maxY, to: backdrop.bounds.height - title.minY, by: 0.5) {
            for x in stride(from: title.minX, to: title.maxX, by: 0.5) {
                let colour = grid.colour(atPoint: CGPoint(x: x, y: y))
                if colour.relativeLuminance > brightest.relativeLuminance {
                    brightest = colour
                }
            }
        }
        window.contentView = nil
        window.close()

        // Assert
        #expect(liveColour == FabricColor.color(.glassLabel))
        #expect(min(brightest.red, brightest.green, brightest.blue) >= 0.98, "\(String(brightest.hex, radix: 16))")
    }

    /// The foreground colour of the first run of `text`.
    static func foreground(of text: NSAttributedString) -> NSColor? {
        (try? AttributedString(text, including: \.appKit))?.runs.first?.appKit.foregroundColor
    }

    /// Every view under `root`, `root` included.
    static func descendants(of root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(descendants)
    }
}

/// An opaque view of one colour, for cut-out renders.
@MainActor
final class SurfaceHost: NSView {
    /// The colour.
    let colour: SRGBValue

    /// A host of `colour` and `size`.
    init(colour: SRGBValue, size: CGSize) {
        self.colour = colour
        super.init(frame: CGRect(origin: .zero, size: size))
    }

    /// Hosts are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Fills the bounds.
    override func draw(_ dirtyRect: NSRect) {
        colour.color.setFill()
        bounds.fill()
    }
}

/// What a new-messages capsule shows and says.
struct JumpReading: Equatable {
    /// The button's VoiceOver label.
    let label: String?
    /// The words drawn.
    let title: String
    /// The tooltip.
    let toolTip: String?
    /// The capsule's width.
    let width: CGFloat

    /// The reading of `capsule` now.
    @MainActor
    init(_ capsule: NewMessagesCapsule) {
        self.init(label: capsule.button.accessibilityLabel(), title: capsule.title.stringValue, toolTip: capsule.button.toolTip, width: capsule.frame.width)
    }

    /// A reading of these values.
    init(label: String?, title: String, toolTip: String?, width: CGFloat) {
        self.label = label
        self.title = title
        self.toolTip = toolTip
        self.width = width
    }
}
