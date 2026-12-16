import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStore
@testable import FabricUI
import Testing

/// Selection and swipe actions in Home, DMs and Mentions.
@MainActor
struct SidebarRowGalleryTests {
    /// The selected room's lock stays drawn in the row's ink while the list has the keyboard: the row's parts keep the
    /// normal background style, so AppKit does not turn the glyph white on the light selected plate.
    @Test(arguments: DesignAppearance.allCases)
    func focusedSelectionKeepsTheJoinRuleGlyphInk(_ appearance: DesignAppearance) throws {
        // Arrange
        let item = try SidebarSamples.item("Design review", access: .closed)
        let row = RoomListRowView(frame: CGRect(x: 0, y: 0, width: 260, height: 28))
        let port = SurfaceHost(colour: FabricColor.resolved(.listWashOpaque, in: appearance), size: row.bounds.size)
        port.appearance = NSAppearance(named: appearance.name)
        port.addSubview(row)
        row.configure(item, density: .compact, listSize: .medium, locale: Locale(identifier: "en_US"), time: "09:00", avatars: RecordingRoomAvatars())

        // Act
        row.isSelected = true
        row.isEmphasized = true
        row.keyboardFocused = true
        port.layoutSubtreeIfNeeded()
        let styles = row.subviews.compactMap { ($0 as? NSControl)?.cell?.backgroundStyle }

        // Assert
        #expect(row.interiorBackgroundStyle == .normal)
        #expect(!styles.isEmpty && styles.allSatisfy { $0 == .normal })
    }

    /// The open Home and DM row keep their original identity clear of the full-height action surfaces, which lie in the
    /// row's plate and share its width equally.
    @Test(arguments: [RoomListDensity.compact, .standard], DesignAppearance.allCases)
    func swipeStateKeepsTitleOutOfBothActions(_ density: RoomListDensity, _ appearance: DesignAppearance) throws {
        // Arrange
        let height: CGFloat = density == .compact ? 28 : 73
        let title = "Design notes for the long conversation that reaches the trailing action slot"
        let item = if density == .compact {
            try SidebarSamples.item(title, access: .open)
        } else {
            try SidebarSamples.person(title, preview: "The map is ready.")
        }
        let row = RoomListRowView(frame: CGRect(x: 0, y: 0, width: 260, height: height))
        let port = SurfaceHost(colour: FabricColor.resolved(.listWashOpaque, in: appearance), size: row.bounds.size)
        port.appearance = NSAppearance(named: appearance.name)
        port.addSubview(row)
        row.configure(item, density: density, listSize: .medium, locale: Locale(identifier: "en_US"), time: "09:00", avatars: RecordingRoomAvatars())
        row.isSelected = true
        row.isEmphasized = true
        port.layoutSubtreeIfNeeded()
        let before = row.partFrames.name
        let originalMark = try #require(density == .compact ? row.partFrames.glyph : row.partFrames.avatar)

        // Act
        row.installSwipe(actions: [RowSwipe(.hideAlerts) {}, RowSwipe(.leave) {}], edge: .trailing) { _ in }
        row.revealSwipe(at: row.swipeWidth)
        port.layoutSubtreeIfNeeded()
        let shown = try #require(row.swipeActionsView)
        let frames = shown.buttons.map { row.convert($0.bounds, from: $0) }
        let alerts = try #require(frames.first)
        let leave = try #require(frames.last)
        let pixels = try PixelGrid(GalleryRenderer.bitmap(of: port))
        let firstInk = pixels.colour(atPoint: CGPoint(x: alerts.midX, y: 1))
        let lastInk = pixels.colour(atPoint: CGPoint(x: leave.midX, y: 1))
        let mark = try #require(density == .compact ? row.partFrames.glyph : row.partFrames.avatar)
        let prefixFont = FabricFont.font(density == .compact ? .listRow : .listSection, list: .medium)
        let prefix = ceil("Design…".size(withAttributes: [.font: prefixFont]).width) + 4

        // Assert
        #expect(frames.count == 2 && alerts.maxX == leave.minX)
        #expect(alerts.height == height && leave.height == height)
        #expect(before.intersects(alerts))
        #expect(!frames.contains { action in row.shownParts.contains { $0.frame.intersects(action) } })
        #expect(row.bounds.contains(mark) && mark.size == originalMark.size)
        #expect(row.partFrames.name.minX < before.minX && row.partFrames.name.width >= prefix)
        #expect(leave.maxX == row.selectionRect.maxX && alerts.minX > row.selectionRect.minX && abs(alerts.width - leave.width) <= 0.5)
        #expect(firstInk.deltaE(to: lastInk) > 5)
    }

    /// Relaying a late picture to the wrong event, truncating the portrait or skipping the accessible open action fails.
    @Test(arguments: [125.0, 260.0], DesignAppearance.allCases)
    func mentionKeepsItsPortraitSnippetAndAction(_ width: Double, _ appearance: DesignAppearance) throws {
        // Arrange
        let event = try EventId("$current:example.org")
        let before = try EventId("$previous:example.org")
        let uri = try MxcUri("mxc://example.org/tern")
        let previous = ActivityMentionCard.Content(
            event: before, address: uri, context: "Jetty · 08:00", sender: "Gull", excerpt: "The tide has turned.", picture: .unknown)
        let input = ActivityMentionCard.Content(
            event: event, address: uri, context: "Landing · 09:00", sender: "Tern",
            excerpt: "The gravel lane was closed. Follow the path below the bridge.", picture: .unknown)
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: width, height: ActivityCardGeometry.mentionHeight))
        let port = SurfaceHost(colour: FabricColor.resolved(.tabField, in: appearance), size: row.bounds.size)
        port.appearance = NSAppearance(named: appearance.name)
        port.addSubview(row)
        row.contrast = ContrastSetting(appearance)
        var opened = false
        let makePicture: (CGFloat) -> (AvatarView, (PersonPictureState) -> Void) = { side in
            let portrait = AvatarView(side: side, surface: .card)
            return (portrait, { state in portrait.show(state.pixels.map(AvatarContent.photo) ?? .personNotKnown) })
        }
        row.configure(previous, makePicture: makePicture) { false }

        // Act
        row.prepareForReuse()
        row.configure(input, makePicture: makePicture) {
            opened = true
            return true
        }
        port.layoutSubtreeIfNeeded()
        let centre = CGPoint(x: 34, y: 48)
        let fallback = try PixelGrid(GalleryRenderer.bitmap(of: port)).colour(atPoint: centre)
        row.showMentionPhoto(SidebarSamples.photo, for: before, address: uri)
        let afterStale = row.activityMention?.picture.pixels
        row.showMentionPhoto(SidebarSamples.photo, for: event, address: uri)
        let photo = try PixelGrid(GalleryRenderer.bitmap(of: port)).colour(atPoint: centre)
        let activated = row.pressTarget.accessibilityPerformPress()

        // Assert
        #expect(row.bounds.height == 99)
        #expect(row.activityMention?.portrait.frame == NSRect(x: 20, y: 34, width: 28, height: 28))
        #expect(row.isMention)
        #expect(row.pressTarget.accessibilityRole() == .button)
        #expect(row.pressTarget.accessibilityLabel() == "Tern, Landing · 09:00, The gravel lane was closed. Follow the path below the bridge.")
        #expect(afterStale == nil)
        #expect(row.activityMention?.picture.pixels === SidebarSamples.photo)
        #expect(fallback.deltaE(to: photo) > 10)
        #expect(activated && opened)
    }
}
