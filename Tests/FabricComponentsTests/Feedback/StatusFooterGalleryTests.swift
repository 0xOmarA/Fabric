import AppKit
import FabricComponents
import Testing

/// The C36 sidebar's mounted status footer collapses and follows the shared row measure.
@MainActor
struct StatusFooterGalleryTests {
    /// The current number of visible lines, with or without overflow.
    enum Example: CaseIterable, Sendable {
        /// No status is drawn.
        case empty
        /// One line takes only its own height.
        case single
        /// Two statuses fit directly in the footer.
        case two
        /// The last row opens the complete list.
        case overflow
        /// A locked account whose connected path reaches no server.
        case lockedServer
        /// A locked account with no working network path.
        case lockedOffline
    }

    /// The accessory claims space only for its rows and the 8 pt below them.
    @Test(arguments: Example.allCases, ComponentGalleryAppearance.allCases)
    func footerKeepsItsRowsAnchoredToTheSidebarBottom(_ example: Example, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let footer = StatusLineStackView()
        let accessory = StatusLineAccessoryController(footer: footer, initialWidth: 260)
        _ = accessory.view
        var heightChanges: [CGFloat] = []
        var opened = 0
        accessory.heightFollower = { heightChanges.append($0) }
        let font = NSFont.systemFont(ofSize: 12.5)
        let style = StatusLineLook(track: .separatorColor, progress: .labelColor)
        let first = StatusLineView(
            text: "Reconnecting", glyph: .waiting, attributes: [.font: font], font: font,
            look: { _ in style }, reducesMotion: { true })
        let second = StatusLineView(
            text: "Preparing your conversations", glyph: .waiting, attributes: [.font: font], font: font,
            look: { _ in style }, reducesMotion: { true })
        let disclosure = StatusPlateButton(hover: { _ in .unemphasizedSelectedContentBackgroundColor })
        disclosure.title = "3 more…"
        let moreGlyph = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil) ?? NSImage()
        let overflow = StatusLineView(
            text: "3 more…", placement: .overflow, glyph: .symbol(moreGlyph), attributes: [.font: font], font: font,
            button: disclosure, look: { _ in style }, reducesMotion: { true }, action: { opened += 1 })
        let weather = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil) ?? NSImage()
        let noPath = NSImage(systemSymbolName: "wifi.slash", accessibilityDescription: nil) ?? NSImage()
        let unreachable = StatusLineView(
            text: "Can't reach example.org · Fabric will keep trying", glyph: .symbol(weather), attributes: [.font: font], font: font,
            look: { _ in style })
        let offline = StatusLineView(
            text: "Offline · Fabric will reconnect", glyph: .symbol(noPath), attributes: [.font: font], font: font,
            look: { _ in style })
        let rows: [StatusLineView] = switch example {
        case .empty: []
        case .single: [first]
        case .two: [first, second]
        case .overflow: [first, overflow]
        case .lockedServer: [unreachable]
        case .lockedOffline: [offline]
        }

        // Act
        footer.installRows(rows)
        let pixels = try #require(ComponentGallery.bitmap(size: CGSize(width: 260, height: 100), appearance: appearance) { _ in
            footer.wantsLayer = true
            NSAppearance(named: appearance.appearance)?.performAsCurrentDrawingAppearance {
                footer.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            return footer
        })
        try FrameGalleryPicture.write(pixels, named: "health-footer-\(example)-\(appearance)")
        let measured = footer.contentHeight
        let hidden = accessory.isHidden
        let lastBottom = rows.last?.frame.maxY
        let gap: CGFloat =
            if rows.count == 2, let first = rows.first, let last = rows.last { last.frame.minY - first.frame.maxY } else { 0 }
        if example == .overflow {
            disclosure.performClick(nil)
        }
        footer.installRows([])

        // Assert
        #expect(pixels.pixelsWide == 520)
        #expect(hidden == rows.isEmpty && accessory.isHidden)
        let measuredRows = rows.reduce(CGFloat.zero) { $0 + $1.rowHeight(forWidth: 260) }
        #expect(measured == (rows.isEmpty ? 0 : measuredRows + 8))
        #expect(lastBottom == (rows.isEmpty ? nil : 92))
        #expect(gap == 0 && heightChanges == [measured, 0])
        #expect(footer.subviews.isEmpty && !footer.isAccessibilityElement())
        #expect(disclosure.attributedTitle.string == "3 more…" && opened == (example == .overflow ? 1 : 0))
        if example == .lockedServer || example == .lockedOffline {
            let current = try #require(rows.first)
            let expected = example == .lockedServer ? "Can't reach example.org" : "Offline"
            #expect(current.label.stringValue.hasPrefix(expected) && current.button == nil)
            #expect(current.accessibilityLabel() == current.label.stringValue)
        }
    }

    /// A closed source leaves its full failure and destination in the footer, with a separate remedy when available.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func forwardFailureKeepsItsReasonDestinationAndActions(_ recoverable: Bool, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let reason = recoverable
            ? "The message wasn't forwarded because the disk is full."
            : "The message wasn't forwarded because it was removed or can't be read any more."
        let sentence = "\(reason) The destination was the Waterfront Planning conversation."
        let font = NSFont.systemFont(ofSize: 12.5)
        let actionFont = NSFont.boldSystemFont(ofSize: font.pointSize)
        let width: CGFloat = 220
        let link = LinkButtonPresentation(font: actionFont, showsUnderlineAtRest: true, role: .status, ink: { .linkColor })
        let retry = recoverable ? NSButton() : nil
        if let retry { link.install(on: retry, title: "Try Again") }
        let close = IconButtonView(
            image: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 10, weight: .regular)),
            label: "", shape: IconButtonShape(side: 16, radius: 4),
            colours: IconButtonColours(ink: .secondaryLabelColor, hover: .unemphasizedSelectedContentBackgroundColor))
        let glyph = try #require(NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil))
        let footer = StatusLineStackView()
        var presses: [String] = []
        let row = StatusLineView(
            text: sentence, glyph: .symbol(glyph), attributes: [.font: font], font: font, wrapsFullText: true,
            button: retry, dismissButton: close,
            look: { _ in StatusLineLook(track: .separatorColor, progress: .labelColor, glyphTint: .secondaryLabelColor, text: .labelColor) },
            action: { presses.append("retry") }, dismiss: { presses.append("dismiss") })

        // Act
        footer.installRows([row])
        let size = CGSize(width: width, height: row.rowHeight(forWidth: width) + 8)
        let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            footer.wantsLayer = true
            NSAppearance(named: appearance.appearance)?.performAsCurrentDrawingAppearance {
                footer.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            row.setHovered(true)
            return footer
        })
        try FrameGalleryPicture.write(image, named: "health-footer-forward-\(recoverable ? "retry" : "dismiss")-\(appearance)")
        retry?.performClick(nil)
        close.performClick(nil)

        // Assert
        #expect(row.frame.maxY + 8 == size.height && row.bounds.contains(row.label.frame))
        #expect(row.label.stringValue == sentence && row.accessibilityLabel() == sentence)
        #expect(row.label.maximumNumberOfLines == 0 && row.label.cell?.truncatesLastVisibleLine == false)
        #expect(row.label.frame.height > 2 * NSLayoutManager().defaultLineHeight(for: font))
        #expect(row.showsDismiss && !close.frame.intersects(row.label.frame))
        #expect(row.bounds.contains(close.frame) && close.frame.size == CGSize(width: 16, height: 16))
        #expect(row.accessibilityCustomActions()?.map(\.name) == ["Dismiss"])
        #expect(presses == (recoverable ? ["retry", "dismiss"] : ["dismiss"]))
        if let retry {
            #expect(row.bounds.contains(retry.frame) && retry.frame.minY == row.label.frame.maxY + 2)
            #expect(close.frame.maxX == width - 16, "the close keeps the trailing corner (N28L-3): \(close.frame)")
            #expect(retry.frame.minX == row.label.frame.minX && !retry.frame.intersects(close.frame))
        } else {
            #expect(close.frame.maxX == width - 16 && close.frame.minX >= row.label.frame.maxX + StatusLineView.dismissGap)
        }
    }
}
