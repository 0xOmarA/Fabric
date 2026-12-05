import AppKit
import FabricComponents
import Foundation
import Testing

/// C49 reactions use one layout for their capsule, labels, and reserved Add Reaction slot.
@MainActor
struct ReactionLayoutTests {
    /// The default text scale's measurements in C49 and SM35.
    static let metrics = ReactionLayoutMetrics(height: 24, addWidth: 34, gap: 4, padding: 8)
    /// The emoji's measured font.
    static let emojiFont = NSFont.systemFont(ofSize: 15)
    /// The count's measured font.
    static let countFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)

    /// Increasing the count keeps the pill and moves the Add Reaction slot across the wrap threshold.
    @Test func aWiderCountWrapsTheReservedSlotWithTheSameHeightUsedForPlacement() throws {
        // Arrange
        let initial = Self.layout(count: "9", width: 360)
        let singleDigit = try #require(initial.pills.first)
        let boundary = singleDigit.frame.width + 4 + 34

        // Act
        let atBoundary = Self.layout(count: "9", width: boundary)
        let grew = Self.layout(count: "10", width: boundary)
        let mirrored = try #require(grew.pills.first)
        let rtl = grew.frame(mirrored.frame, direction: .rightToLeft)

        // Assert
        #expect(atBoundary.height == 24)
        #expect(atBoundary.addSlot?.maxX == boundary)
        #expect(grew.addSlot == CGRect(x: 0, y: 28, width: 34, height: 24))
        #expect(grew.height == 52)
        #expect(rtl.maxX == boundary)
        #expect(mirrored.emojiOrigin.x == 8 && mirrored.countOrigin.x > 12)
    }

    /// An empty strip keeps no height or Add Reaction slot.
    @Test func noReactionsReserveNoSpace() {
        // Arrange
        let width: CGFloat = 360

        // Act
        let empty = ReactionLayout(labels: [], width: width, metrics: Self.metrics, emojiFont: Self.emojiFont, countFont: Self.countFont)

        // Assert
        #expect(empty.height == 0)
        #expect(empty.pills.isEmpty)
        #expect(empty.addSlot == nil)
    }

    /// The capsule paints in every appearance at the geometry used by the host's control.
    @Test(arguments: ComponentGalleryAppearance.allCases, ReactionFaceState.allCases)
    func theMeasuredCapsulePaintsInsideItsBounds(appearance: ComponentGalleryAppearance, state: ReactionFaceState) throws {
        // Arrange
        let measured = Self.layout(count: "8", width: 360)
        let pill = try #require(measured.pills.first)
        let size = pill.frame.size
        let face = Self.face(pill: pill, state: state)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in face })
        let image = try #require(bitmap.cgImage)
        let pixels = try #require(image.dataProvider?.data as Data?)
        try #require(image.bitsPerPixel == 32 && image.alphaInfo == .premultipliedLast)
        let middle = (image.height / 2) * image.bytesPerRow + (image.width - 12) * 4
        let opacity = pixels[middle + 3]
        let corner = pixels.prefix(4)

        // Assert
        if state == .pending {
            #expect(opacity >= 150 && opacity <= 156)
        } else {
            #expect(opacity == 255)
        }
        #expect(corner == Data([0, 0, 0, 0]))
        #expect(size.height == 24 && size.width > 24)
        if state == .resting || state == .pressed {
            try MessageGalleryPictures.save(bitmap, as: "reaction-face-\(state)-\(appearance)")
        }
    }

    /// A text reaction wider than the 236 pt column keeps the count, gap, and both insets in either direction.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aLongReactionKeepsItsCountInsideTheColumn(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let width: CGFloat = 236
        let key = String(repeating: "custom reaction ", count: 12)
        let label = ReactionLabel(emoji: key, count: "99")
        let layout = ReactionLayout(
            labels: [label], width: width, metrics: ReactionLayoutTests.metrics,
            emojiFont: ReactionLayoutTests.emojiFont, countFont: ReactionLayoutTests.countFont)
        let pill = try #require(layout.pills.first)
        let face = ReactionLayoutTests.face(pill: pill, state: .resting)
        let countWidth = (label.count as NSString).size(withAttributes: [.font: ReactionLayoutTests.countFont]).width

        // Act
        let image = try #require(ComponentGallery.bitmap(size: pill.frame.size, appearance: appearance) { _ in face })
        let clip = try #require(pill.emojiClip)
        let rtl = layout.frame(pill.frame, direction: .rightToLeft)

        // Assert
        #expect(pill.frame == CGRect(x: 0, y: 0, width: width, height: 24) && rtl == pill.frame)
        #expect(clip.minX == 8 && abs(pill.countOrigin.x - clip.maxX - 4) < 0.01)
        #expect(abs(width - pill.countOrigin.x - countWidth - 8) < 0.01)
        #expect(layout.addSlot?.minY == 28)
        #expect(image.pixelsWide == 472 && image.pixelsHigh == 48)
        try MessageGalleryPictures.save(image, as: "long-reaction-key-\(appearance)")
    }

    /// A lone emoji is centred in the slot, and the account's own count takes its own font.
    @Test func aLoneEmojiCentresInItsSlotAndTheOwnCountTakesItsFont() throws {
        // Arrange
        let slotted = ReactionLayoutMetrics(height: 24, addWidth: 34, gap: 4, padding: 8, emojiSlot: 18)
        let bold = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        let emojiWidth = ("🎉" as NSString).size(withAttributes: [.font: Self.emojiFont]).width
        let plain = Self.layout(count: "8", width: 360)

        // Act
        let own = ReactionLayout(
            labels: [ReactionLabel(emoji: "🎉", count: "8", own: true)], width: 360, metrics: slotted,
            emojiFont: Self.emojiFont, countFont: Self.countFont, ownCountFont: bold)
        let pill = try #require(own.pills.first)
        let plainPill = try #require(plain.pills.first)

        // Assert
        #expect(abs(pill.emojiOrigin.x - (8 + (18 - emojiWidth) / 2)) < 0.01)
        #expect(abs(pill.countOrigin.x - (8 + 18 + 4)) < 0.01)
        #expect(pill.countFont == bold && plainPill.countFont == Self.countFont)
    }

    /// The production face with the fixture's current appearance and state.
    static func face(pill: ReactionLayout.Pill, state: ReactionFaceState) -> ReactionPillView {
        let selected = state == .selected || state == .selectedHovered || state == .pending
        let face = ReactionPillView(selected: selected, pending: state == .pending) { hovered in
            ReactionPillPalette(fill: selected ? .systemBlue : .controlBackgroundColor, edge: hovered ? .labelColor : .separatorColor, count: .labelColor)
        }
        face.hovered = state == .hovered || state == .selectedHovered
        face.pressed = state == .pressed
        face.show(pill)
        return face
    }

    /// One measured reaction and its Add Reaction slot, whose visible slot may wrap.
    static func layout(count: String, width: CGFloat) -> ReactionLayout {
        ReactionLayout(
            labels: [ReactionLabel(emoji: "🎉", count: count)], width: width, metrics: metrics, emojiFont: emojiFont, countFont: countFont)
    }
}

/// Reachable colours and alpha on the reaction pill itself. The control owns eligibility, focus, and presses.
enum ReactionFaceState: CaseIterable, Sendable {
    /// A reaction from someone else.
    case resting
    /// A reaction from someone else under the pointer.
    case hovered
    /// The control is held inside its capsule.
    case pressed
    /// A selected reaction from the account.
    case selected
    /// A selected reaction from the account under the pointer.
    case selectedHovered
    /// The account's reaction is still in flight.
    case pending
    /// The room does not allow this account to toggle the reaction.
    case disabled
}
