import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStore
@testable import FabricUI
import Testing

/// The live sidebar row at each shipped pitch and appearance, including native Mentions selection.
@MainActor
struct SidebarRowGalleryTests {
    /// The measured Home density and DM preview pitches.
    nonisolated enum Variant: CaseIterable, Sendable {
        /// Home with the small sidebar preference.
        case homeSmall
        /// Home with the default sidebar preference.
        case homeMedium
        /// Home with the large sidebar preference.
        case homeLarge
        /// A DM without a preview.
        case dmEmpty
        /// A DM with a single preview line.
        case dmOneLine
        /// A DM with a two-line preview.
        case dmTwoLines

        /// The rendered pitch expected for the case.
        var height: CGFloat {
            switch self {
            case .homeSmall: 24
            case .homeMedium: 28
            case .homeLarge: 32
            case .dmEmpty: 68
            case .dmOneLine: 73
            case .dmTwoLines: 94
            }
        }

        /// The list preference of the case.
        var size: ListSize {
            switch self {
            case .homeSmall: .small
            case .homeLarge: .large
            default: .medium
            }
        }

        /// Home uses the inset treatment, DMs use the full row.
        var density: RoomListDensity {
            switch self {
            case .homeSmall, .homeMedium, .homeLarge: .compact
            case .dmEmpty, .dmOneLine, .dmTwoLines: .standard
            }
        }

        /// Long enough to lay out on the intended number of lines at the fixture width.
        var preview: String? {
            switch self {
            case .dmOneLine: "The map is ready."
            case .dmTwoLines: "The marked route passes the old landing, then follows the gravel lane west to the mill. Meet where the lane turns."
            default: nil
            }
        }
    }

    /// Each distinct look the conversation rows draw. The action itself switches the selected room on mouse-down.
    nonisolated enum State: CaseIterable, Sendable {
        /// No pointer or cursor.
        case rest
        /// The pointer is inside but the row is not chosen.
        case hover
        /// The active window's current room.
        case selected
        /// A chosen row in a window that is not key.
        case selectedInactive
        /// A keyboard cursor over an unopened room.
        case focused
        /// Selection wins over hover, with a separate focus stroke.
        case selectedFocused

        /// Whether the row is chosen in this case.
        var isSelected: Bool { self == .selected || self == .selectedInactive || self == .selectedFocused }
        /// Whether the row holds the keyboard cursor.
        var hasFocus: Bool { self == .focused || self == .selectedFocused }
        /// The fill from the measured row's state, sampled well inside the edges.
        var centreRole: ThemeColourRole {
            switch self {
            case .rest, .focused: .listWashOpaque
            case .hover: .listHover
            case .selected, .selectedFocused: .listSelected
            case .selectedInactive: .listSelectedInactive
            }
        }
    }

    /// One conversation size and interaction state in the gallery.
    nonisolated struct Specimen: Sendable, CustomTestStringConvertible {
        /// The row density and measured pitch.
        let variant: Variant
        /// The interaction look.
        let state: State
        /// Each combination of size and interaction state.
        static let all = Variant.allCases.flatMap { variant in State.allCases.map { Self(variant: variant, state: $0) } }
        /// The size and state reported by a failed assertion.
        var testDescription: String { "\(variant) \(state)" }
    }

    /// A short pitch, wrong preview wrap, fill painted into the compact gutter, wrong inactive ink or focus on hover fails.
    @Test(arguments: Specimen.all, DesignAppearance.allCases)
    func conversationStates(_ specimen: Specimen, _ appearance: DesignAppearance) throws {
        // Arrange
        let variant = specimen.variant
        let state = specimen.state
        let item = try SidebarSamples.person("Tern", preview: variant.preview)
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: variant.height))
        let port = SurfaceHost(colour: FabricColor.resolved(.listWashOpaque, in: appearance), size: row.bounds.size)
        port.appearance = NSAppearance(named: appearance.name)
        port.addSubview(row)
        row.contrast = ContrastSetting(appearance)
        row.configure(item, density: variant.density, listSize: variant.size, locale: Locale(identifier: "en_US"), time: "09:00", avatars: RecordingRoomAvatars())

        // Act
        row.windowKey = state == .selectedInactive ? .notKey : .key
        row.showHover(state == .hover || state == .selectedFocused)
        row.isSelected = state.isSelected
        row.keyboardFocused = state.hasFocus
        port.layoutSubtreeIfNeeded()
        let pixels = try PixelGrid(GalleryRenderer.bitmap(of: port))
        let isCompact = variant.density == .compact
        let inside = pixels.colour(atPoint: CGPoint(x: 110, y: 12))
        let gutter = pixels.colour(atPoint: CGPoint(x: 1, y: 12))
        let focus = pixels.colour(atPoint: CGPoint(x: 110, y: 3))
        let wash = FabricColor.resolved(.listWashOpaque, in: appearance)
        let plate = FabricColor.resolved(state.centreRole, in: appearance).over(wash)
        let ring = FabricColor.resolved(state.isSelected ? .listSelectedText : .listFocusRing, in: appearance).over(plate)

        // Assert
        #expect(variant.density.rowHeight(variant.size, previewLines: row.previewLines) == variant.height)
        #expect(row.selectionRect == NSRect(x: isCompact ? 8 : 0, y: 0, width: isCompact ? 244 : 260, height: variant.height))
        #expect(row.pillRadius == (isCompact ? 6 : 0))
        #expect(row.focusRingRect == (state.hasFocus ? row.selectionRect.insetBy(dx: 3, dy: 3) : nil))
        #expect(inside.deltaE(to: plate) < 1)
        #expect(gutter.deltaE(to: isCompact ? wash : plate) < 1)
        #expect(focus.deltaE(to: state.hasFocus ? ring : plate) < 1)
    }

    /// The selected room's lock stays drawn in the row's ink while the list has the keyboard: the row's parts keep the
    /// normal background style, so AppKit does not turn the glyph white on the light selected plate.
    @Test(arguments: DesignAppearance.allCases)
    func focusedSelectionKeepsTheJoinRuleGlyphInk(_ appearance: DesignAppearance) throws {
        // Arrange
        let item = try SidebarSamples.item("Design review", access: .closed)
        let row = RoomListRowView(frame: CGRect(x: 0, y: 0, width: 260, height: Variant.homeMedium.height))
        let port = SurfaceHost(colour: FabricColor.resolved(.listWashOpaque, in: appearance), size: row.bounds.size)
        port.appearance = NSAppearance(named: appearance.name)
        port.addSubview(row)
        row.configure(item, density: .compact, listSize: Variant.homeMedium.size, locale: Locale(identifier: "en_US"), time: "09:00", avatars: RecordingRoomAvatars())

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
    @Test(arguments: [Variant.homeMedium, Variant.dmOneLine], DesignAppearance.allCases)
    func swipeStateKeepsTitleOutOfBothActions(_ variant: Variant, _ appearance: DesignAppearance) throws {
        // Arrange
        let title = "Design notes for the long conversation that reaches the trailing action slot"
        let item = if variant.density == .compact {
            try SidebarSamples.item(title, access: .open)
        } else {
            try SidebarSamples.person(title, preview: variant.preview)
        }
        let row = RoomListRowView(frame: CGRect(x: 0, y: 0, width: 260, height: variant.height))
        let port = SurfaceHost(colour: FabricColor.resolved(.listWashOpaque, in: appearance), size: row.bounds.size)
        port.appearance = NSAppearance(named: appearance.name)
        port.addSubview(row)
        row.configure(item, density: variant.density, listSize: variant.size, locale: Locale(identifier: "en_US"), time: "09:00", avatars: RecordingRoomAvatars())
        row.isSelected = true
        row.isEmphasized = true
        port.layoutSubtreeIfNeeded()
        let before = row.partFrames.name
        let originalMark = try #require(variant.density == .compact ? row.partFrames.glyph : row.partFrames.avatar)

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
        let mark = try #require(variant.density == .compact ? row.partFrames.glyph : row.partFrames.avatar)
        let prefixFont = FabricFont.font(variant.density == .compact ? .listRow : .listSection, list: variant.size)
        let prefix = ceil("Design…".size(withAttributes: [.font: prefixFont]).width) + 4

        // Assert
        #expect(frames.count == 2 && alerts.maxX == leave.minX)
        #expect(alerts.height == variant.height && leave.height == variant.height)
        #expect(before.intersects(alerts))
        #expect(!frames.contains { action in row.shownParts.contains { $0.frame.intersects(action) } })
        #expect(row.bounds.contains(mark) && mark.size == originalMark.size)
        #expect(row.partFrames.name.minX < before.minX && row.partFrames.name.width >= prefix)
        #expect(leave.maxX == row.selectionRect.maxX && alerts.minX > row.selectionRect.minX && abs(alerts.width - leave.width) <= 0.5)
        #expect(firstInk.deltaE(to: lastInk) > 5)
    }

    /// An invitation's lock, room name and unread dot remain identifiable on a narrow sidebar.
    @Test(arguments: [200, 260], DesignAppearance.allCases)
    func compactInvitationNamesTheRoomBeforeTruncatingItsInviter(width: Int, appearance: DesignAppearance) throws {
        // Arrange
        let title = "Invitation to the table"
        let address = try UserId("@long-inviter-name:community.example.org")
        let item = RoomListItem(
            id: try RoomId("!table:example.org"), section: .invites, title: .plain(UserText(title)), avatar: .none,
            preview: .invitation(from: InviterName(user: address, name: nil)), badge: .none,
            directness: .notDirect, encryption: .unknown, sendQueue: .empty, health: .healthy)
        let row = RoomListRowView(frame: CGRect(x: 0, y: 0, width: width, height: 28))
        let port = SurfaceHost(colour: FabricColor.resolved(.listWashOpaque, in: appearance), size: row.bounds.size)
        port.appearance = NSAppearance(named: appearance.name)
        port.addSubview(row)

        // Act
        row.configure(item, density: .compact, locale: Locale(identifier: "en_US"), avatars: RecordingRoomAvatars())
        port.layoutSubtreeIfNeeded()
        _ = try GalleryRenderer.bitmap(of: port)

        // Assert
        let dot = try #require(row.shownParts.first { $0.part == "dot" })
        let suffix = try #require(row.shownParts.first { $0.part == "suffix" })
        #expect(row.partFrames.glyph?.width ?? 0 > 0)
        #expect(row.partFrames.name.width >= (width == 260 ? 126 : 88))
        #expect(suffix.frame.minX > row.partFrames.name.maxX && suffix.frame.maxX < dot.frame.minX)
        #expect(row.toolTip?.contains(title) == true)
        #expect(row.toolTip?.contains(address.rawValue) == true && row.spokenLabel?.contains(address.rawValue) == true)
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
