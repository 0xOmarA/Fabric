import AppKit
import FabricComponents
import Testing

/// The compact invitation keeps the room name usable beside its secondary address.
@MainActor
struct SidebarInvitationGalleryTests {
    /// A narrow label drops whole words and keeps the full useful suffix.
    @Test func roomTitleElisionKeepsWholeWords() {
        // Arrange
        let title = "Help Desk: Developer Relations"

        // Act
        let fitsSuffix = SidebarNameFit.shortened(title) { $0.count <= 22 }
        let fitsContext = SidebarNameFit.shortened(title) { $0.count <= 26 }
        let oneWord = SidebarNameFit.shortened("Internationalization") { $0.count <= 10 }

        // Assert
        #expect(fitsSuffix == "… Developer Relations")
        #expect(fitsContext == "Help … Developer Relations")
        #expect(oneWord == nil)
    }

    /// Trailing decoration cannot take up the space needed to identify the channel.
    @Test func punctuationSuffixKeepsTheLeadingName() {
        // Arrange
        let title = "Launch notes 版本 تحديثات ···················"

        // Act
        let shown = SidebarNameFit.shortened(title) { $0.count <= 24 }

        // Assert
        #expect(shown?.hasPrefix("Launch notes") == true)
        #expect(shown?.hasSuffix("…") == true)
    }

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

    /// Two invitations from one inviter stay distinguishable: each room name keeps its first words before the shared
    /// address, and the invitation dot keeps clear of the address at the narrowest and the default width (C-140).
    @Test(arguments: ComponentGalleryAppearance.allCases, [200, 260])
    func twoInvitationsFromOneInviterShowTheirRoomNames(appearance: ComponentGalleryAppearance, rowWidth: Int) throws {
        // Arrange
        let titles = ["Reading circle notes", "Reading group archive"]
        let address = "@alexandra.konstantinopoulou:community.example.org"
        let rowHeight: CGFloat = 28
        let size = CGSize(width: CGFloat(rowWidth), height: rowHeight * 2)
        let textStart: CGFloat = 46
        let trailingInset: CGFloat = 16
        let dotSide: CGFloat = 8
        let trailingWidth = trailingInset + dotSide + 14
        let gap: CGFloat = 6
        let available = size.width - textStart - trailingWidth
        let dark = appearance == .dark || appearance == .increasedDark
        let view = ActivityCardField(fill: dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.98, alpha: 1))
        view.frame = CGRect(origin: .zero, size: size)

        // Act
        var rows: [(room: NSTextField, inviter: NSTextField, dot: NSView, natural: CGFloat)] = []
        for (index, title) in titles.enumerated() {
            let room = NSTextField(labelWithString: title)
            let inviter = NSTextField(labelWithString: address)
            room.font = .systemFont(ofSize: 14, weight: .semibold)
            inviter.font = .systemFont(ofSize: 12)
            inviter.textColor = .secondaryLabelColor
            for label in [room, inviter] {
                label.maximumNumberOfLines = 1
                label.lineBreakMode = .byTruncatingTail
                label.sizeToFit()
            }
            let natural = ceil(room.attributedStringValue.size().width) + 4
            let widths = SidebarInvitationText(
                name: natural, inviter: ceil(inviter.attributedStringValue.size().width) + 4, gap: gap, available: available)
            let y = size.height - rowHeight * CGFloat(index + 1)
            room.frame = CGRect(x: textStart, y: y + 6, width: widths.nameWidth, height: room.frame.height)
            inviter.frame = CGRect(x: room.frame.maxX + gap, y: y + 6, width: widths.inviterWidth, height: inviter.frame.height)
            let dot = NSView(frame: CGRect(x: size.width - trailingInset - dotSide, y: y + (rowHeight - dotSide) / 2, width: dotSide, height: dotSide))
            dot.wantsLayer = true
            dot.layer?.cornerRadius = dotSide / 2
            dot.layer?.backgroundColor = (dark ? NSColor.white : NSColor.black).cgColor
            [room, inviter, dot].forEach(view.addSubview)
            rows.append((room, inviter, dot, natural))
        }
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        try RowsGalleryArtifact.write(bitmap, named: "invitations-one-inviter-\(rowWidth)", appearance: appearance)

        // Assert
        let floor: CGFloat = rowWidth == 260 ? 140 : 92
        #expect(rows.allSatisfy { $0.room.frame.width >= min($0.natural, floor) })
        #expect(rows.allSatisfy { $0.inviter.frame.width > 0 && $0.inviter.frame.maxX <= $0.dot.frame.minX - gap })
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
