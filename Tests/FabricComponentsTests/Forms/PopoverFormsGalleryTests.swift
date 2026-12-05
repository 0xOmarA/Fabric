import AppKit
import FabricComponents
import Testing

/// Renders the same bounded popover list, clipped card and action menu used by forms.
@MainActor
struct PopoverFormsGalleryTests {
    /// A compact group, its empty section and its scrolling state keep the title outside the rows.
    @Test(arguments: ComponentGalleryAppearance.allCases, [0, 2, 20])
    func groupedListPinsItsTitle(appearance: ComponentGalleryAppearance, count: Int) throws {
        // Arrange
        _ = NSApplication.shared
        let font = NSFont.systemFont(ofSize: 13)
        let entries = (0..<count).map { number in
            let image = NSImageView(image: NSImage(systemSymbolName: "person.crop.circle.fill", accessibilityDescription: nil) ?? NSImage())
            return AppKitPopoverListView.Person(name: "Reader \(number + 1)", detail: number == 0 ? "10:20 AM" : nil, avatar: image)
        }
        let groups = [AppKitPopoverListView.Group(title: "Tuesday", count: count, rows: entries),
                      AppKitPopoverListView.Group(title: "No Votes", count: 0, rows: [])]
        let look = AppKitPopoverListView.Look(fonts: (.boldSystemFont(ofSize: 13.5), .boldSystemFont(ofSize: 12.5), font, .systemFont(ofSize: 12)),
                                              body: .labelColor, metadata: .secondaryLabelColor)
        let list = AppKitPopoverListView(title: "Poll Details", groups: groups, look: look)
        if count == 20 {
            list.scroll.scrollerStyle = .legacy
        }
        let paper = NSBox()

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: list.frame.size, appearance: appearance) { _ in
            paper.boxType = .custom
            paper.borderWidth = 0
            paper.fillColor = .windowBackgroundColor
            paper.titlePosition = .noTitle
            paper.contentViewMargins = .zero
            paper.contentView = list
            return paper
        })
        try FrameGalleryPicture.write(bitmap, named: "grouped-list-\(appearance)-\(count)")

        // Assert
        #expect(bitmap.pixelsWide == 600)
        #expect(list.heading.frame.minY == list.scroll.frame.maxY + 9)
        #expect(list.lines.count == count + 2)
        #expect(list.lines.last?.kind == .group("No Votes", 0))
        #expect(list.frame.height == min(420, 36 + CGFloat(count + 2) * 28 + 16))
        #expect(((list.scroll.documentView?.frame.height ?? 0) > list.scroll.frame.height) == (count == 20))
        let rows = (list.scroll.documentView?.subviews ?? []).compactMap { $0 as? CompactListRowView }
        let details = rows.map(\.detail).filter { !$0.isHidden }
        #expect(rows.count == count + 2)
        #expect((list.scroll.contentSize.width < list.frame.width) == (count == 20))
        #expect(rows.allSatisfy { $0.frame.width == list.scroll.contentSize.width })
        #expect(details.allSatisfy { $0.frame.width >= ceil($0.attributedStringValue.size().width) + 4 })
    }

    /// Poll Details' list takes the keyboard: Tab and ⇧Tab stay on it, the arrows and End scroll it, and Escape goes to
    /// its owner (B-109: the first Tab used to open the toolbar's Search under the popover).
    @Test
    func listKeepsTheKeyboardInsidePollDetails() throws {
        // Arrange
        _ = NSApplication.shared
        let font = NSFont.systemFont(ofSize: 13)
        let entries = (0..<20).map { number in
            AppKitPopoverListView.Person(name: "Reader \(number + 1)", detail: nil, avatar: NSView())
        }
        let look = AppKitPopoverListView.Look(fonts: (.boldSystemFont(ofSize: 13.5), .boldSystemFont(ofSize: 12.5), font, font),
                                              body: .labelColor, metadata: .secondaryLabelColor)
        let list = AppKitPopoverListView(title: "Poll Details", groups: [.init(title: "Tuesday", count: 20, rows: entries)], look: look)
        let window = NSWindow(contentRect: list.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let owner = EscapeRecorder(frame: list.frame)
        window.contentView = owner
        owner.addSubview(list)
        owner.layoutSubtreeIfNeeded()
        let clip = list.scroll.contentView

        // Act
        let tookKeyboard = window.makeFirstResponder(list)
        list.insertTab(nil)
        let afterTab = window.firstResponder
        list.insertBacktab(nil)
        let afterBacktab = window.firstResponder
        list.moveDown(nil)
        let afterDown = clip.bounds.minY
        list.scrollToEndOfDocument(nil)
        let atEnd = clip.bounds.maxY
        list.moveDown(nil)
        let pastEnd = clip.bounds.maxY
        list.cancelOperation(nil)
        var closed = 0
        list.escape = { closed += 1 }
        list.cancelOperation(nil)

        // Assert
        #expect(tookKeyboard)
        #expect(afterTab === list && afterBacktab === list)
        #expect(afterDown == AppKitPopoverListView.rowHeight)
        #expect(atEnd == list.scroll.documentView?.frame.height && pastEnd == atEnd)
        #expect(owner.escapes == 1 && closed == 1)
        window.close()
    }

    /// The popover's content view, which hears the Escape its list passes on.
    final class EscapeRecorder: NSView {
        /// How many times Escape arrived.
        private(set) var escapes = 0

        /// Counts one Escape.
        override func cancelOperation(_ sender: Any?) {
            escapes += 1
        }
    }

    /// Progress, an empty result and a retry remain below the same title.
    @Test(arguments: ComponentGalleryAppearance.allCases, FeedbackState.allCases)
    func feedbackKeepsTheTitle(appearance: ComponentGalleryAppearance, state: FeedbackState) throws {
        // Arrange
        let type = NSFont.systemFont(ofSize: 13)
        let look = AppKitPopoverListView.Look(fonts: (.boldSystemFont(ofSize: 13.5), type, type, type),
                                              body: .labelColor, metadata: .secondaryLabelColor)
        let label = NSTextField(labelWithString: state.caption)
        label.alignment = .center
        let status = NSView()
        status.addSubview(label)
        label.frame = CGRect(x: 12, y: state == .retry ? 49 : 18, width: 276, height: 20)
        if state == .retry {
            let button = ContentButtonView(.title("Try Again", .systemFont(ofSize: 13, weight: .semibold)),
                                           metrics: .init(height: 26, radius: 6, padding: 12, outlineWidth: 0)) { _, _, _ in
                ContentButtonColours(fill: .controlBackgroundColor, ink: .labelColor)
            }
            let width = button.intrinsicContentSize.width
            button.frame = CGRect(x: (300 - width) / 2, y: 12, width: width, height: 26)
            status.addSubview(button)
        }
        let height: CGFloat = state == .retry ? 84 : 56
        let list = AppKitPopoverListView(title: "Poll Details", groups: [], look: look, feedback: .init(view: status, height: height))

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: list.frame.size, appearance: appearance) { _ in
            FormGalleryBackdrop.show(behind: list, appearance: appearance)
            return list
        })
        try FrameGalleryPicture.write(bitmap, named: "poll-feedback-\(appearance)-\(state)")

        // Assert
        #expect(list.frame.size == CGSize(width: 300, height: 36 + height))
        #expect(status.isDescendant(of: list) && !list.scroll.isDescendant(of: list) && list.lines.isEmpty)
        #expect(status.frame.maxY < list.heading.frame.minY)
        #expect(status.subviews.compactMap { $0 as? NSButton }.map(\.title) == (state == .retry ? ["Try Again"] : []))
    }

    /// The three content states while there are no voting groups to display.
    nonisolated enum FeedbackState: CaseIterable, Sendable {
        /// Votes are being read.
        case waiting
        /// No tally is available.
        case empty
        /// The read failed and can be repeated.
        case retry

        /// The words shown in this state.
        var caption: String {
            switch self {
            case .waiting: "Reading votes…"
            case .empty: "No votes to show."
            case .retry: "Couldn’t load votes."
            }
        }
    }

    /// Standard mode has the shadow margin and increased contrast can drop that shadow without refitting.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func clippedCardKeepsItsMargin(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        _ = NSApplication.shared
        let heading = NSTextField(labelWithString: "Ask to Join")
        heading.frame = CGRect(x: 16, y: 46, width: 200, height: 20)
        let action = NSButton(title: "Send Request", target: nil, action: nil)
        action.frame = CGRect(x: 167, y: 10, width: 117, height: 28)
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 84))
        content.addSubview(heading)
        content.addSubview(action)
        let card = CardPopoverFrame(content: content) { _ in
            let shadow = appearance.increasedContrast ? nil : CardPopoverFrame.Shadow(ink: .black.withAlphaComponent(0.28),
                                                                                       radius: 12, offset: CGSize(width: 0, height: -4))
            return CardPopoverFrame.Look(fill: .windowBackgroundColor, edge: .separatorColor, shadow: shadow)
        }

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: card.frame.size, appearance: appearance) { _ in card })
        try FrameGalleryPicture.write(bitmap, named: "form-popover-\(appearance)")

        // Assert
        #expect(card.card.frame == CGRect(x: 24, y: 24, width: 300, height: 84))
        #expect(card.card.layer?.masksToBounds == true && card.card.layer?.cornerRadius == 8)
        let edgeLayer = card.layer?.sublayers?.compactMap { $0 as? ComponentInsideEdgeLayer }.first
        let edge = try #require(edgeLayer)
        #expect(edge.frame == card.card.frame)
        #expect(card.layer?.shadowOpacity == (appearance.increasedContrast ? 0 : 1))
    }

    /// When late actions need more room than the host can give them, rows scroll inside the box below the toolbar.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func menuGrowthKeepsItsFirstActionVisible(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        _ = NSApplication.shared
        let host = CGRect(x: 0, y: 0, width: 760, height: 480)
        let toolbar = CGRect(x: 0, y: 0, width: host.width, height: 52)
        let content = MenuCardViewport.placementBounds(in: host, contentLayout: host, toolbar: toolbar, flipped: true)
        let early = MenuFace(count: 4)
        let late = MenuFace(count: 23)

        // Act
        let openings = try [early, late].map { menu in
            let size = MenuCardViewport.fittedSize(menu.natural, in: content)
            menu.frame = CGRect(origin: MenuCardViewport.origin(CGPoint(x: 365, y: 83), size: size, in: content), size: size)
            let view = FlippedCanvas(frame: host)
            let band = NSBox(frame: toolbar)
            band.boxType = .custom
            band.fillColor = .selectedControlColor
            band.borderWidth = 0
            band.titlePosition = .noTitle
            view.addSubview(band)
            view.addSubview(menu)
            let bitmap = try #require(ComponentGallery.bitmap(size: host.size, appearance: appearance) { _ in view })
            try FrameGalleryPicture.write(bitmap, named: "menu-growth-\(appearance)-\(menu.frames.count)")
            return menu.frame
        }

        // Assert
        #expect(openings.allSatisfy { $0.minY >= toolbar.maxY + MenuCardViewport.margin })
        #expect(openings[1].height > openings[0].height && openings[1].height < late.natural.height)
        #expect(late.viewport.visible(late.frames[0], offset: 0).height == AppKitMenuCardSurface.rowHeight)
    }

    /// Keeps the test toolbar in the same coordinate space used by the menu viewport.
    private final class FlippedCanvas: NSView {
        /// The toolbar starts at the top of the host.
        override var isFlipped: Bool { true }
    }

    /// The temporary layer that supplies fixture content to the real menu renderer.
    private final class MenuFace: NSView {
        /// Measured rows in reading order.
        let frames: [CGRect]

        /// Builds compact actions of the kit's measured pitch.
        init(count: Int) {
            frames = (0..<count).map {
                CGRect(x: 0, y: AppKitMenuCardSurface.padding + CGFloat($0) * AppKitMenuCardSurface.rowHeight,
                       width: 0, height: AppKitMenuCardSurface.rowHeight)
            }
            super.init(frame: .zero)
            AppKitMenuCardSurface.install(on: self)
        }

        /// The gallery supplies the current measured rows.
        required init?(coder: NSCoder) { nil }

        /// A menu starts with its primary action at the top.
        override var isFlipped: Bool { true }

        /// Full measured size before the toolbar bounds are applied.
        var natural: CGSize { CGSize(width: AppKitMenuCardSurface.width, height: (frames.last?.maxY ?? 0) + AppKitMenuCardSurface.padding) }

        /// The current visible area excluding the clipped rows.
        var viewport: MenuCardViewport { MenuCardViewport(bounds: bounds, listHeight: natural.height, pinnedStart: nil) }

        /// Draws the same selected, disabled and ordinary roles the app supplies.
        override func draw(_ dirtyRect: CGRect) {
            let look = AppKitMenuCardSurface.Look(
                font: .systemFont(ofSize: 15), hintFont: .systemFont(ofSize: 13), chevronFont: .systemFont(ofSize: 17),
                fill: .windowBackgroundColor, edge: .separatorColor, highlight: .selectedControlColor, selected: .selectedControlTextColor,
                body: .labelColor, subtle: .secondaryLabelColor, destructive: .systemRed, heading: .secondaryLabelColor, chosen: .linkColor,
                check: nil)
            AppKitMenuCardSurface.draw(frames: frames, in: viewport, offset: 0, symbols: false, look: look) { number in
                AppKitMenuCardSurface.Item(
                    title: number == 0 ? "Edit message" : "Device \(number)", subtitle: nil, trailing: number == 0 ? "E" : nil,
                    image: nil, isEnabled: number != 1, isHighlighted: number == 0, isDestructive: false, hasSubmenu: number == 2)
            }
        }
    }
}
