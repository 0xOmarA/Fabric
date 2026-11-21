import AppKit
import FabricComponents
import FabricCore
import Testing

/// Members rows use one identity column for joined members, invitations and requests.
@MainActor
struct DetailsMemberRowGalleryTests {
    /// A member's role and name stay fixed as the native More button becomes reachable.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func memberMoreKeepsTheColumns(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let colours = DetailsGalleryPictures.palette(appearance)
        let name = NSTextField(labelWithString: "")
        let role = NSTextField(labelWithString: "Moderator")
        role.textColor = colours.ink
        let portrait = try Self.portrait()
        let detail = NSTextField(labelWithString: "")
        let more = DetailsGalleryPictures.button("⋯", ink: colours.ink)
        let face = DetailsMemberRowFace(inset: 28, portrait: portrait, name: name, detail: detail, role: role, more: more)
        face.showName("Mara Avery Montgomery with a long member name", suffix: nil, font: .boldSystemFont(ofSize: 15), ink: colours.ink,
                      seal: nil, presence: (true, .systemGreen))
        let size = CGSize(width: 360, height: 60)
        more.isHidden = true

        // Act
        let resting = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in DetailsGalleryPictures.card(face, size: size, appearance: appearance) })
        let before = (name.frame, role.frame)
        more.isHidden = false
        face.needsLayout = true
        let active = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in DetailsGalleryPictures.card(face, size: size, appearance: appearance) })
        try DetailsGalleryPictures.write(resting, named: "detail-member-rest", appearance: appearance)
        try DetailsGalleryPictures.write(active, named: "detail-member-more", appearance: appearance)

        // Assert
        #expect(name.frame == before.0 && role.frame == before.1)
        #expect(more.frame.width == 26 && more.frame.height == 26)
        #expect(more.frame.minX - role.frame.maxX == 10)
        #expect(portrait.frame.size == CGSize(width: 36, height: 36))
    }

    /// A request gives its note and time the same column as the name and keeps available actions trailing.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func requestedMembershipKeepsTheSecondaryLine(canApprove: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let colours = DetailsGalleryPictures.palette(appearance)
        let name = NSTextField(labelWithString: "Mara Avery")
        name.textColor = colours.ink
        let detail = NSTextField(labelWithString: "I’m working on the next release with two other teams.")
        let time = NSTextField(labelWithString: "4:25 PM")
        for label in [detail, time] {
            label.font = .systemFont(ofSize: 12.5)
            label.textColor = colours.ink.withAlphaComponent(0.7)
        }
        let approval = NSColor(srgbRed: 0, green: 0.48, blue: 0.35, alpha: 1)
        let approve = Self.button("Approve", fill: approval, ink: .white, rule: nil)
        let decline = Self.button("Decline", fill: .clear, ink: colours.ink, rule: colours.rule)
        let actions = MemberRequestActions(approve: .init(approve) { CGSize(width: 72, height: 26) },
                                           decline: .init(decline) { CGSize(width: 72, height: 26) })
        approve.isHidden = !canApprove
        decline.isHidden = false
        let face = DetailsMemberRowFace(inset: 28, portrait: try Self.portrait(), name: name, detail: detail, time: time,
                                        actions: actions, fitActions: actions.place)

        // Act
        let size = CGSize(width: 580, height: 60)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in DetailsGalleryPictures.card(face, size: size, appearance: appearance) })
        try DetailsGalleryPictures.write(bitmap, named: "detail-request-\(canApprove ? "both" : "decline")", appearance: appearance)

        // Assert
        #expect(detail.frame.minX == name.frame.minX && detail.frame.minY > name.frame.minY)
        #expect(detail.frame.maxX < actions.frame.minX && decline.frame.height == 26)
        #expect(time.frame.minY == detail.frame.minY && detail.frame.maxX < time.frame.minX)
        #expect(detail.lineBreakMode == .byTruncatingTail)
        #expect(approve.isHidden != canApprove)
        if canApprove {
            #expect(approve.frame.minX - decline.frame.maxX == 8)
            #expect(approve.layer?.backgroundColor == approval.cgColor)
            #expect(approve.layer?.cornerRadius == DetailsMemberRowMetrics.actionRadius)
        }
    }

    /// The three faces offered by the invitation's current capability and operation.
    enum InvitationAction: String, CaseIterable, Sendable {
        /// The account cannot revoke this invitation.
        case readOnly = "read-only"
        /// Revoke is available.
        case ready = "revoke"
        /// The clicked action is disabled until a server answer.
        case working = "revoking"
    }

    /// A pending invitation uses the same portrait and line with an absent, available or held action.
    @Test(arguments: InvitationAction.allCases, ComponentGalleryAppearance.allCases)
    func pendingInvitationFitsItsIdentity(action: InvitationAction, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let colours = DetailsGalleryPictures.palette(appearance)
        let name = NSTextField(labelWithString: "Mara Avery")
        name.textColor = colours.ink
        let reason = NSTextField(labelWithString: "Pending · Invited by Celia")
        reason.textColor = colours.ink.withAlphaComponent(0.7)
        let portrait = Self.invitationPicture()
        let working = action == .working
        let revoke = Self.button(working ? "Revoking…" : "Revoke", fill: .clear, ink: colours.ink, rule: colours.rule, height: 28, radius: 4)
        revoke.isHidden = action == .readOnly
        revoke.isEnabled = !working
        let face = DetailsMemberRowFace(inset: 28, portrait: portrait, name: name, detail: reason, actions: revoke) { trailing, height in
            guard !revoke.isHidden else { return trailing }
            let size = revoke.intrinsicContentSize
            revoke.frame = CGRect(x: trailing - size.width, y: (height - size.height) / 2, width: size.width, height: size.height)
            return revoke.frame.minX - 12
        }

        // Act
        let size = CGSize(width: 400, height: 60)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in DetailsGalleryPictures.card(face, size: size, appearance: appearance) })
        try DetailsGalleryPictures.write(bitmap, named: "detail-invitation-\(action.rawValue)", appearance: appearance)

        // Assert
        #expect(reason.frame.minX - portrait.frame.maxX == 12)
        #expect(revoke.isHidden == (action == .readOnly) && revoke.isEnabled != working)
        #expect(!reason.isHidden && reason.stringValue == "Pending · Invited by Celia")
    }

    /// Supplies the shared native action face with its forward or outlined colour roles.
    private static func button(
        _ title: String, fill: NSColor, ink: NSColor, rule: NSColor?, height: CGFloat = DetailsMemberRowMetrics.accessory,
        radius: CGFloat = DetailsMemberRowMetrics.actionRadius
    ) -> PillAction {
        let edge = CALayer()
        let words = NSTextField(labelWithString: "")
        let button = PillAction(
            placement: .details, words: words, height: height, radius: radius, outlined: true, edge: edge,
            placeEdge: { rect, radius, width, colour in
                edge.frame = rect
                edge.cornerRadius = radius
                edge.borderWidth = colour == nil ? 0 : width
                edge.borderColor = colour
            }, palette: { _, _, enabled in
                let words = enabled ? ink : ink.withAlphaComponent(0.45)
                return PillAction.Palette(fill: fill, text: words, glyph: words, outline: rule)
            })
        button.showPill(title: title, image: nil, width: 0, menuImage: nil)
        return button
    }

    /// Supplies a fixture monogram in the same tile variant as the live invitation.
    private static func invitationPicture() -> PersonPictureView {
        let side = DetailsMemberRowMetrics.picture
        let picture = PersonPictureView(size: .avatar(side))
        let monogram = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            NSColor(srgbRed: 0.24, green: 0.34, blue: 0.50, alpha: 1).setFill()
            rect.fill()
            let letter = NSAttributedString(string: "M", attributes: [.font: NSFont.boldSystemFont(ofSize: 16), .foregroundColor: NSColor.white])
            let size = letter.size()
            letter.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            return true
        }
        picture.showRoom(monogram)
        return picture
    }

    /// Supplies a generated picture in the same role as the Members table.
    private static func portrait() throws -> PersonPictureView {
        let picture = PersonPictureView(size: .avatar(36))
        picture.show(.generated(try UserId("@mara:example.org")))
        return picture
    }
}
