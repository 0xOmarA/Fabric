import AppKit
import FabricUI
import Foundation
import Testing

/// The glass controls, content card and empty states of DESIGN.md C15, C20 and C21, and the display options the
/// production drawing reads.
@MainActor
@Suite
struct ComponentTests {
    /// Glass circles take the four sizes as circles (corner radius half the size) holding a borderless button that
    /// carries its label and tooltip and takes keyboard focus (it does not refuse first responder); the floating buttons read "Go Up" and "Jump to
    /// Mention"; the capsule reads "1 New Message" and "12 New Messages" and widens with its words.
    @Test func glassControlsCarryTheirSizesLabelsAndKeyboardReach() {
        // Arrange
        let circles = GlassCircleSize.allCases.map { GlassCircleButton(size: $0, symbol: .add, label: "Add") }
        let goUp = GlassCircleButton(size: .size32, symbol: .goUp, label: FloatingJump.goUp.label)

        // Act
        let capsule = NewMessagesCapsule(count: 1)
        let oneLabel = capsule.button.accessibilityLabel()
        let oneWidth = capsule.frame.width
        capsule.update(count: 12)

        // Assert
        #expect(circles.map(\.cornerRadius) == [9, 12, 15, 16])
        #expect(circles.map(\.frame.width) == [18, 24, 30, 32])
        #expect(circles.allSatisfy { !$0.button.isBordered && $0.contentView === $0.button && !$0.button.refusesFirstResponder })
        #expect(goUp.button.accessibilityLabel() == "Go Up" && goUp.button.toolTip == "Go Up")
        #expect(FloatingJump.mention.label == "Jump to Mention")
        #expect(oneLabel == "1 New Message")
        #expect(capsule.button.accessibilityLabel() == "12 New Messages")
        #expect(capsule.frame.width > oneWidth)
        #expect(capsule.cornerRadius == NewMessagesCapsule.height / 2)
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
        }
        #expect(capsules[1].arrow.frame.minX > capsules[1].title.frame.maxX)
        #expect(capsules[2].arrow.frame.maxX < capsules[2].title.frame.minX)
    }

    /// The capsule's arrow takes its words' size (2.8: a symbol's size and weight match the text beside it): the words
    /// are 13 pt regular, the arrow is framed at its own image size, so nothing squeezes it into its alignment
    /// rectangle, and its drawn ink is at least 0.85 of the words' point size high (`arrow.down`'s ink is 0.92 of its
    /// point size: an 11 pt arrow, or one scaled into its alignment rectangle, falls short); it is tinted as the words.
    @Test func newMessagesArrowMatchesItsWords() throws {
        // Arrange
        let capsule = NewMessagesCapsule(count: 12)

        // Act
        capsule.layoutSubtreeIfNeeded()
        let image = try #require(capsule.arrow.image)
        let ink = try #require(SymbolInk.bounds(of: image))
        let drawnHeight = ink.height * capsule.arrow.frame.height / image.size.height
        let font = try #require(capsule.title.font)

        // Assert
        #expect(font.pointSize == 13)
        #expect(NewMessagesCapsule.weight == .regular)
        #expect(capsule.arrow.frame.size == image.size)
        #expect(drawnHeight >= 0.85 * font.pointSize, "\(drawnHeight)")
        #expect(capsule.arrow.contentTintColor == capsule.title.textColor)
    }

    /// A waiting bubble fades as a whole (2.6 `bubblePending`, "the bubble at 60% opacity"): the view holding the fill
    /// and the text takes 0.6, or 0.8 under Increase Contrast, as one group, the bubble layer itself stays opaque so the
    /// fill is not faded twice, and the text is inside the faded view; a settled bubble is opaque.
    @Test func pendingBubbleFadesWithItsText() throws {
        // Arrange
        let stops = BubbleStops(top: SRGBValue(hex: 0x409CFF), bottom: SRGBValue(hex: 0x0091FF))
        let pending = BubbleStyle(side: .sent, tail: .curled, variant: .own(.sent, stops), waiting: .pending)
        var settled = pending
        settled.waiting = .settled
        let views = [
            GalleryBubbleView(bubble: pending, text: "On my way", options: .standard),
            GalleryBubbleView(bubble: pending, text: "On my way", options: DisplayOptions(contrast: .increased)),
            GalleryBubbleView(bubble: settled, text: "On my way", options: .standard),
        ]

        // Act
        for view in views {
            view.layoutSubtreeIfNeeded()
        }

        // Assert
        #expect(abs(views[0].alphaValue - 0.6) < 0.001)
        #expect(abs(views[1].alphaValue - 0.8) < 0.001)
        #expect(views[2].alphaValue == 1)
        #expect(views.allSatisfy { $0.bubble.opacity == 1 })
        #expect(views.allSatisfy { view in view.subviews.contains { subview in view.label.map { subview === $0 } == true } })
    }

    /// The sidebar's search empty state draws as 40 [M 40, M66]: three bands of ink, the symbol 51 pt high and about
    /// 50 wide in `tertiaryLabelColor`, the title "No Results" 86 pt wide (17 bold, no query after it) at label
    /// strength, and the text 203 pt wide (11 regular; 13 regular is 234) in `secondaryLabelColor`, 18.5 pt of ink under the symbol and 12
    /// under the title; `ContentUnavailableView`'s own styling (secondary title, 15 to 17 pt text, a 35 pt symbol)
    /// fails it.
    @Test func searchEmptyStateDrawsAsMessages() throws {
        // Arrange
        let backdrop = OpaqueBackdrop(frame: CGRect(x: 0, y: 0, width: 420, height: 260))
        let host = FabricUnavailableView.hosting(.search)
        host.frame = backdrop.bounds
        backdrop.addSubview(host)
        let window = NSWindow(contentRect: backdrop.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = DesignAppearance.dark.appearance
        window.contentView = backdrop
        window.layoutIfNeeded()
        backdrop.layoutSubtreeIfNeeded()
        backdrop.displayIfNeeded()

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: backdrop))
        let bands = Self.inkBands(in: grid, scale: CGFloat(grid.width) / backdrop.bounds.width, background: FabricColor.resolved(.overlayOpaque, in: .dark))
        window.contentView = nil
        window.close()
        let label = FabricColor.resolved(.label, in: .dark).over(FabricColor.resolved(.overlayOpaque, in: .dark))
        let secondary = FabricColor.resolved(.secondaryLabel, in: .dark).over(FabricColor.resolved(.overlayOpaque, in: .dark))
        let tertiary = FabricColor.resolved(.tertiaryLabel, in: .dark).over(FabricColor.resolved(.overlayOpaque, in: .dark))

        // Assert
        try #require(bands.count == 3, "\(bands)")
        let symbol = bands[0], title = bands[1], text = bands[2]
        #expect(abs(symbol.height - 51) <= 1.5 && abs(symbol.width - 50) <= 2, "\(symbol)")
        #expect(abs(title.width - 86) <= 3, "\(title)")
        #expect(abs(text.width - 203) <= 8, "\(text)")
        #expect(abs(title.top - symbol.bottom - 18.5) <= 1.5, "\(bands)")
        #expect(abs(text.top - title.bottom - 12) <= 1.5, "\(bands)")
        #expect(title.peak.deltaE(to: label) <= 6, "\(title.peak.hex)")
        #expect(text.peak.deltaE(to: secondary) <= 6, "\(text.peak.hex)")
        #expect(symbol.peak.deltaE(to: tertiary) <= 6, "\(symbol.peak.hex)")
    }

    /// The horizontal bands of a render whose pixels differ from `background`, top first, in points (y down) at `scale`
    /// pixels per point, with the colour of each band's brightest pixel.
    static func inkBands(in grid: PixelGrid, scale: CGFloat, background: SRGBValue) -> [InkBand] {
        var bands: [InkBand] = []
        var open: InkBand?
        // The stored word of the last pixel found within the background's tolerance: most pixels are that one colour, so
        // they are skipped without working their colour out.
        var plain: UInt32?
        for y in 0...grid.height {
            var row: InkBand?
            if y < grid.height {
                for x in 0..<grid.width {
                    let word = grid.packed(x: x, y: y)
                    guard word != plain else {
                        continue
                    }
                    let pixel = grid[x: x, y: y]
                    let value = SRGBValue(red: pixel.red, green: pixel.green, blue: pixel.blue)
                    guard abs(value.red - background.red) > 0.08 || abs(value.green - background.green) > 0.08 || abs(value.blue - background.blue) > 0.08 else {
                        plain = word
                        continue
                    }
                    let point = CGFloat(x) / scale, top = CGFloat(y) / scale
                    let brighter = row.map { value.red > $0.peak.red } ?? true
                    row = InkBand(
                        top: top, bottom: top + 1 / scale, minX: min(row?.minX ?? point, point), maxX: max(row?.maxX ?? point, point + 1 / scale),
                        peak: brighter ? value : row?.peak ?? value)
                }
            }
            switch (open, row) {
            case (nil, let row?): open = row
            case (let band?, let row?):
                open = InkBand(
                    top: band.top, bottom: row.bottom, minX: min(band.minX, row.minX), maxX: max(band.maxX, row.maxX),
                    peak: row.peak.red > band.peak.red ? row.peak : band.peak)
            case (let band?, nil):
                bands.append(band)
                open = nil
            case (nil, nil): break
            }
        }
        return bands
    }

    /// A bubble whose text wraps is as wide as its widest laid-out line plus the two insets, not as wide as the wrap
    /// limit, so its trailing padding equals its leading one (C5 Size, M26); its words start at the inset, and the label
    /// draws them in as many lines as were measured, so a one-line bubble's words stay on one line; a photo bubble holds no
    /// text view. The sample's long last word cannot join the first line, which therefore ends well short of the wrap
    /// limit at both scales.
    @Test func wrappedBubbleIsAsWideAsItsWidestLine() throws {
        // Arrange
        let scales: [TranscriptScale] = [.standard, .size26]
        let text = "Bring the extra rope and cams: Llanfairpwllgwyngyll"

        // Act
        let views = scales.map { scale in
            GalleryBubbleView(
                bubble: GalleryBubble.received.style(side: .received, position: .single, scale: scale, appearance: .dark), text: text, options: .standard)
        }
        let oneLiners = scales.map { scale in
            GalleryBubbleView(
                bubble: GalleryBubble.sent.style(side: .sent, position: .single, scale: scale, appearance: .dark), text: GalleryBubble.sent.text,
                options: .standard)
        }
        let photo = GalleryBubbleView(
            bubble: GalleryBubble.media.style(side: .sent, position: .single, scale: .standard, appearance: .dark), text: "", options: .standard)
        for view in views + oneLiners {
            view.layoutSubtreeIfNeeded()
        }

        // Assert
        for (scale, view) in zip(scales, views) {
            let font = FabricFont.font(.bubbleBody, scale: scale)
            let limit = BubbleGeometry.textWidthLimit(transcriptWidth: GalleryBubbleView.transcriptWidth * scale.factor, scale: scale)
            let lines = GalleryBubbleView.measure(text, font: font, limit: limit)
            let oneLine = GalleryBubbleView.measure(text, font: font, limit: .greatestFiniteMagnitude)
            let inset = FabricMetric[.bubbleInsetH, scale: scale]
            #expect(lines.height > oneLine.height && lines.width < limit - 1, "\(scale): the sample must wrap")
            let firstLine = GalleryBubbleView.measure("Bring the extra rope and cams:", font: font, limit: .greatestFiniteMagnitude)
            #expect(lines.width == firstLine.width, "\(scale): the widest line is \(lines.width) pt with the space it wraps at")
            #expect(view.bodySize.width == lines.width + 2 * inset, "\(scale): \(view.bodySize.width) vs \(lines.width)")
            let label = try #require(view.label)
            let padding = TextFieldPadding.horizontal
            #expect(label.frame.width == lines.width + 2 * padding && label.frame.minX + padding - view.bodyFrame.minX == inset, "\(scale)")
            let cell = try #require(label.cell)
            let needed = cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: label.frame.width, height: 10_000)).height
            #expect(needed <= label.frame.height + 0.5, "\(scale): the text needs \(needed) pt, the label has \(label.frame.height)")
        }
        for (scale, view) in zip(scales, oneLiners) {
            let label = try #require(view.label)
            let cell = try #require(label.cell)
            let needed = cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: label.frame.width, height: 10_000)).height
            let line = GalleryBubbleView.measure(GalleryBubble.sent.text, font: FabricFont.font(.bubbleBody, scale: scale), limit: .greatestFiniteMagnitude)
            #expect(needed <= line.height + 0.5 && label.frame.height == line.height, "\(scale): one line needs \(needed) pt")
        }
        #expect(photo.label == nil && photo.subviews.isEmpty)
    }

    /// Every gallery bubble with text, on each side and at both gallery scales, gives its label room for the lines it
    /// was measured in (the field's own padding included), so no word moves to a line the body has no room for: an
    /// emoji-only message keeps both emoji, a one-line bubble its whole sentence.
    @Test func everyGalleryBubbleKeepsItsTextOnItsMeasuredLines() throws {
        // Arrange
        let scales: [TranscriptScale] = [.standard, .size26]

        // Act
        let views = scales.flatMap { scale in
            GalleryBubble.allCases.flatMap { bubble in
                bubble.sides.map { side in
                    GalleryBubbleView(
                        bubble: bubble.style(side: side, position: .single, scale: scale, appearance: .dark), text: bubble.text, options: .standard)
                }
            }
        }
        for view in views {
            view.layoutSubtreeIfNeeded()
        }

        // Assert
        let labelled = views.filter { $0.label != nil }
        #expect(labelled.count == 2 * 7)
        for view in labelled {
            let label = try #require(view.label)
            let cell = try #require(label.cell)
            let needed = cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: label.frame.width, height: 10_000)).height
            #expect(needed <= label.frame.height + 0.5, "\(view.style.variant) \(view.style.side) \(view.style.scale): needs \(needed), has \(label.frame.height)")
        }
    }

    /// A content card is at most 520 pt wide, its trailing button is the primary one (Return) and a destructive button
    /// says so; pressing a button runs its action; the card is never glass; an empty state shows at most two small
    /// buttons; skeletons wait 150 ms before they appear.
    @Test func cardsAndEmptyStatesFollowTheirLimits() {
        // Arrange
        var pressed: [String] = []
        let content = ContentCardContent(symbol: .warning, title: "Title", body: "Body", buttons: [
            CardButton(title: "Remove", role: .destructive) { pressed.append("remove") }, CardButton(title: "Try Again", role: .primary) { pressed.append("retry") },
        ])
        let card = ContentCardView(content: content, options: .standard)
        let buttons = (0..<3).map { CardButton(title: "B\($0)", role: .secondary) {} }

        // Act
        let size = card.fittingSize(forWidth: 900)
        card.buttonViews[1].performClick(nil)
        let empty = TextOnlyEmptyStateView(title: "No Conversation Selected", body: nil, buttons: buttons)

        // Assert
        #expect(size.width == 520)
        #expect(card.buttonViews.allSatisfy { $0.keyEquivalent.isEmpty })
        #expect(card.buttonViews[0].hasDestructiveAction)
        #expect(pressed == ["retry"])
        #expect(card.subviews.allSatisfy { !($0 is NSGlassEffectView) })
        #expect(empty.buttonViews.count == 2)
        #expect(empty.buttonViews.allSatisfy { $0.controlSize == .small })
        #expect(SkeletonView.delay == .milliseconds(150))
    }

    /// The text-only empty state draws as 44 [M 44, M72]: two bands of ink, the body's capitals 23 pt below the title's
    /// baseline (an 8 pt gap between the fields gives about 16), each in `secondaryLabelColor`.
    @Test func textOnlyEmptyStateSpacesItsBodyAsMessages() throws {
        // Arrange
        let backdrop = OpaqueBackdrop(frame: CGRect(x: 0, y: 0, width: 480, height: 200))
        let empty = TextOnlyEmptyStateView(title: "No Conversation Selected", body: "Messages you receive appear here.", buttons: [])
        empty.frame = backdrop.bounds
        backdrop.addSubview(empty)
        let window = NSWindow(contentRect: backdrop.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = DesignAppearance.dark.appearance
        window.contentView = backdrop
        window.layoutIfNeeded()
        backdrop.layoutSubtreeIfNeeded()
        backdrop.displayIfNeeded()

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: backdrop))
        let background = FabricColor.resolved(.overlayOpaque, in: .dark)
        let bands = Self.inkBands(in: grid, scale: CGFloat(grid.width) / backdrop.bounds.width, background: background)
        window.contentView = nil
        window.close()
        let secondary = FabricColor.resolved(.secondaryLabel, in: .dark).over(background)

        // Assert
        try #require(bands.count == 2, "\(bands)")
        let title = bands[0], text = bands[1]
        #expect(abs(text.top - title.bottom - FabricMetric[.emptyTitleToBody]) <= 1, "\(bands)")
        #expect(FabricMetric[.emptyTitleToBody] == 23)
        #expect(title.peak.deltaE(to: secondary) <= 6, "\(title.peak.hex)")
        #expect(text.peak.deltaE(to: secondary) <= 6, "\(text.peak.hex)")
    }

    /// Renders draw label roles on glass at full opacity (DESIGN.md 5.4): a glass circle's `labelColor` symbol, #DCDCDC
    /// at the role's alpha offscreen, draws white in dark, while the live button keeps the role until a render.
    @Test func glassLabelsDrawOpaqueInRenders() throws {
        // Arrange
        let backdrop = OpaqueBackdrop(frame: CGRect(x: 0, y: 0, width: 60, height: 60))
        let circle = GlassCircleButton(size: .size30, symbol: .add, label: "Add")
        circle.frame = CGRect(x: 15, y: 15, width: 30, height: 30)
        backdrop.addSubview(circle)
        let window = NSWindow(contentRect: backdrop.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = DesignAppearance.dark.appearance
        window.contentView = backdrop
        window.layoutIfNeeded()
        backdrop.layoutSubtreeIfNeeded()
        let liveTint = circle.button.contentTintColor

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: backdrop))
        let bands = Self.inkBands(in: grid, scale: CGFloat(grid.width) / backdrop.bounds.width, background: SRGBValue(hex: 0x000000))
        window.contentView = nil
        window.close()

        // Assert
        #expect(liveTint == FabricColor.color(.label))
        let brightest = try #require(bands.map(\.peak).max { $0.red < $1.red })
        #expect(min(brightest.red, brightest.green, brightest.blue) >= 0.98, "\(brightest.hex)")
    }

    /// The gallery's content cards carry the words, symbols and buttons the spec gives each use (3.14, 3.20), so the
    /// packages that copy them copy the spec: the identity change with the warning triangle, its sentence, Not Now and
    /// Verify Alice…; another person's request as its title alone with Verify… and not the verified seal; a server
    /// notice titled with its server and Show Notice trailing; no card takes Return.
    @Test func galleryCardsSayWhatTheSpecSays() throws {
        // Arrange
        let spec = try SpecTables.prose(of: ["### 3.14", "### 3.20"])

        // Act
        let identity = GalleryCard.identityChange.content
        let request = GalleryCard.verificationRequest.content
        let notice = GalleryCard.serverNotice.content

        // Assert
        #expect(identity.symbol == .warning)
        #expect(spec.contains("title \"\(identity.title)\""))
        #expect(spec.contains("body \"\(identity.body ?? "")\""))
        #expect(identity.buttons.map(\.title) == ["Not Now", "Verify Alice…"] && identity.buttons.last?.role == .primary)
        #expect(spec.contains("buttons Not Now and Verify Alice…"))
        #expect(request.symbol == .verificationRequest && request.symbol != .verified)
        #expect(spec.contains("\"\(request.title)\"") && request.body == nil)
        #expect(request.buttons.last?.title == "Verify…" && request.buttons.last?.role == .primary)
        #expect(spec.contains("the title \"\(notice.title)\""))
        #expect(spec.contains("text reads \"\(notice.body ?? "")\""))
        #expect(notice.buttons.last?.title == "Show Notice" && notice.buttons.last?.role == .primary)
        for card in GalleryCard.allCases {
            #expect(ContentCardView(content: card.content, options: .standard).buttonViews.allSatisfy { $0.keyEquivalent.isEmpty }, "\(card)")
        }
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
}

/// A horizontal band of ink in a render, in points (y down).
struct InkBand: CustomStringConvertible {
    /// The band's top.
    let top: CGFloat
    /// The band's bottom.
    let bottom: CGFloat
    /// The leftmost ink.
    let minX: CGFloat
    /// The rightmost ink.
    let maxX: CGFloat
    /// The brightest pixel's colour.
    let peak: SRGBValue

    /// The band's height.
    var height: CGFloat {
        bottom - top
    }

    /// The band's width.
    var width: CGFloat {
        maxX - minX
    }

    /// The band for test messages.
    var description: String {
        "y \(top)...\(bottom) x \(minX)...\(maxX) peak \(String(peak.hex, radix: 16))"
    }
}

/// An opaque backdrop in the window background colour, for render probes of views that draw no background.
final class OpaqueBackdrop: NSView {
    /// Lays out top to bottom.
    override var isFlipped: Bool {
        true
    }

    /// Fills the window background.
    override func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.overlayOpaque).setFill()
        dirtyRect.fill()
    }
}
