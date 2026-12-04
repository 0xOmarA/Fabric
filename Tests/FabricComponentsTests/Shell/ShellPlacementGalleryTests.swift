import AppKit
import FabricComponents
import Testing

/// The window field leaves room for only the currently mounted bottom accessories.
@MainActor
struct ShellPlacementGalleryTests {
    /// A closing account notice eases its shelf out (B-98): at rest it is the notice and its gutter; halfway the split
    /// view's foot stays one gutter above the notice, which keeps its height as it slides under the foot; at 0 the split
    /// view has the room an account with no notice has.
    /// Its `placement` helper gives the placement with the notice's shelf showing `reveal`.
    @Test func aClosingNoticeShelfMovesTheSplitWithIt() throws {
        // Arrange
        let bounds = CGRect(x: 0, y: 0, width: 760, height: 480)
        func placement(_ height: CGFloat, reveal: CGFloat = 1) -> WindowFieldSurface.ShellPlacement {
            WindowFieldSurface.ShellPlacement(
                in: bounds, toolbar: 40, railWidth: 72, gutter: 4, rightToLeft: false, accountNoticeHeight: height, callStripHeight: 0,
                accountNoticeReveal: reveal)
        }

        // Act
        let none = placement(0)
        let rest = placement(48)
        let halfway = placement(48, reveal: 0.5)
        let gone = placement(48, reveal: 0)
        let notice = try #require(halfway.accountNotice)

        // Assert
        #expect(rest.accountNotice?.maxY == bounds.height - 4 && rest.split.maxY == bounds.height - 4 - 4 - 48)
        #expect(notice.height == 48 && notice.minY == bounds.height - 26 && notice.minY - halfway.split.maxY == 4)
        #expect(halfway.split.maxY > rest.split.maxY && halfway.split.maxY < none.split.maxY)
        #expect(gone.split == none.split)
    }

    /// A visible transcript with a sidebar permission remedy keeps its empty space through the window's foot.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func compactPermissionPreservesTheConversationHeight(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 760, height: 480)
        let bounds = CGRect(origin: .zero, size: size)
        let compact = WindowFieldSurface.ShellPlacement(
            in: bounds, toolbar: 40, railWidth: 72, gutter: 0, rightToLeft: false, accountNoticeHeight: 0, callStripHeight: 0)
        let withAccountBand = WindowFieldSurface.ShellPlacement(
            in: bounds, toolbar: 40, railWidth: 72, gutter: 0, rightToLeft: false, accountNoticeHeight: 48, callStripHeight: 0)
        let mirrored = WindowFieldSurface.ShellPlacement(
            in: bounds, toolbar: 40, railWidth: 72, gutter: 4, rightToLeft: true, accountNoticeHeight: 48, callStripHeight: 40)
        let view = FlippedContainerView(frame: bounds)
        let split = RightCardPlacement.ClearSplitView()
        split.frame = compact.split
        split.isVertical = true
        let rail = NSView(frame: compact.rail)
        let sidebar = FlippedContainerView(frame: CGRect(x: 0, y: 0, width: 260, height: compact.split.height))
        let conversation = NSView(frame: CGRect(x: 260, y: 0, width: compact.split.width - 260, height: compact.split.height))
        let footer = StatusLineStackView()
        let symbol = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil) ?? NSImage()
        let link = StatusPlateButton(hover: { _ in .controlAccentColor })
        let close = IconButtonView(
            image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close"), label: "Close", shape: IconButtonShape(side: 16, radius: 4),
            colours: IconButtonColours(ink: .labelColor, hover: .separatorColor))
        let ink: NSColor = appearance == .dark || appearance == .increasedDark ? .white : .black
        let font = NSFont.systemFont(ofSize: 12.5)
        var opened = 0
        var dismissed = 0
        let status = StatusLineView(
            text: "Notifications are off for Fabric", glyph: .symbol(symbol), attributes: [.font: font, .foregroundColor: ink], font: font,
            button: link, dismissButton: close, look: { _ in .init(track: .separatorColor, progress: ink, glyphTint: .systemOrange) },
            action: { opened += 1 }, dismiss: { dismissed += 1 })
        link.title = "Turn On…"
        footer.frame = CGRect(x: 0, y: 0, width: 260, height: sidebar.frame.height)
        footer.installRows([status])
        view.addSubview(rail)
        view.addSubview(split)
        split.addArrangedSubview(sidebar)
        split.addArrangedSubview(conversation)
        split.setPosition(260, ofDividerAt: 0)
        sidebar.addSubview(footer)

        // Act
        status.setHovered(true)
        let rendered = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            NSAppearance(named: appearance.appearance)?.performAsCurrentDrawingAppearance {
                Self.fill(view, with: .windowBackgroundColor)
                Self.fill(rail, with: .underPageBackgroundColor)
                Self.fill(sidebar, with: .controlBackgroundColor)
                Self.fill(conversation, with: .textBackgroundColor)
            }
            return view
        })
        try FrameGalleryPicture.write(rendered, named: "shell-sidebar-permission-\(appearance)")
        link.performClick(nil)
        close.performClick(nil)

        // Assert
        #expect(split.dividerThickness == 0 && split.arrangedSubviews.count == 2)
        #expect(compact.accountNotice == nil && compact.split.maxY == bounds.height)
        #expect(compact.split.height - withAccountBand.split.height == 48)
        #expect(status.frame.maxY == sidebar.bounds.height - 8)
        #expect(status.showsDismiss && link.frame.maxX < close.frame.minX)
        #expect(opened == 1 && dismissed == 1)
        #expect(mirrored.rail.minX == bounds.width - 72 && mirrored.split.minX == 0)
        #expect(mirrored.split.maxY + 4 == mirrored.accountNotice?.minY)
        #expect((mirrored.accountNotice?.maxY ?? 0) + 4 == mirrored.callStrip?.minY)
    }

    /// Backing roles make the geometry visible in both gallery appearances.
    private static func fill(_ view: NSView, with colour: NSColor) {
        view.wantsLayer = true
        view.layer?.backgroundColor = colour.cgColor
    }
}
