import AppKit
import FabricComponents
import Testing

/// The compact invitation keeps the room name usable beside its secondary address.
@MainActor
struct SidebarInvitationGalleryTests {
    /// The narrow row and the default row both put the name before a long address.
    @Test(arguments: ComponentGalleryAppearance.allCases, [200, 260])
    func longInviterLeavesRoomForTheRoomName(appearance: ComponentGalleryAppearance, rowWidth: Int) throws {
        // Arrange
        let room = NSTextField(labelWithString: "Invitation to the table")
        let inviter = NSTextField(labelWithString: "@very-long-inviter-identity:community.example.org")
        room.font = .systemFont(ofSize: 14, weight: .semibold)
        inviter.font = .systemFont(ofSize: 12)
        for label in [room, inviter] {
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            label.sizeToFit()
        }
        let naturalTitle = ceil(room.attributedStringValue.size().width) + 4
        let naturalAddress = ceil(inviter.attributedStringValue.size().width) + 4
        let size = CGSize(width: rowWidth, height: 28)
        let textStart: CGFloat = 46
        let trailingWidth: CGFloat = 38
        let gap: CGFloat = 6
        let available = size.width - textStart - trailingWidth

        // Act
        let widths = SidebarInvitationText(name: naturalTitle, inviter: naturalAddress, gap: gap, available: available)
        let view = NSView(frame: CGRect(origin: .zero, size: size))
        room.frame = CGRect(x: textStart, y: 6, width: widths.nameWidth, height: room.frame.height)
        inviter.frame = CGRect(x: room.frame.maxX + gap, y: 6, width: widths.inviterWidth, height: inviter.frame.height)
        view.addSubview(room)
        view.addSubview(inviter)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        try RowsGalleryArtifact.write(bitmap, named: "invitation-\(rowWidth)", appearance: appearance)

        // Assert
        #expect(bitmap.pixelsWide >= rowWidth)
        #expect(room.frame.width >= min(naturalTitle, rowWidth == 260 ? 140 : 92))
        #expect(inviter.frame.width > 0 && inviter.frame.width < naturalAddress)
        #expect(inviter.frame.maxX <= size.width - trailingWidth)
        #expect(widths.isTruncated)
    }

    /// A nearly fitting title may use a few more points when there is room for the shortened address.
    @Test func nearbyTitleKeepsItsLastWord() {
        // Arrange
        let available: CGFloat = 176

        // Act
        let parts = SidebarInvitationText(name: 151, inviter: 220, gap: 6, available: available)

        // Assert
        #expect(parts.nameWidth == 151 && parts.inviterWidth == 19)
        #expect(parts.isTruncated)
    }

    /// Short strings keep their measured widths when both can fit.
    @Test func shortInvitationKeepsItsNaturalWidths() {
        // Arrange
        let width: CGFloat = 200

        // Act
        let parts = SidebarInvitationText(name: 74, inviter: 81, gap: 6, available: width)

        // Assert
        #expect(parts.nameWidth == 74 && parts.inviterWidth == 81)
        #expect(!parts.isTruncated)
    }
}
