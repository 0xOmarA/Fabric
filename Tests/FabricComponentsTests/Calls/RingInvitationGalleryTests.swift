import AppKit
import FabricComponents
import Testing

/// Draws the incoming card's measured text and response shapes without opening an invitation.
@MainActor
struct RingInvitationGalleryTests {
    /// Caller/account combinations and the room's answer capability.
    enum Example: CaseIterable, Sendable {
        /// A caller with two available responses.
        case ordinary
        /// Both identities need truncation.
        case twoLongNames
        /// The room offers a decline alone.
        case declineOnly
        /// The first room read is still outstanding.
        case checkingPermission
        /// Responses remain visible but are disabled while a request is pending.
        case pending
        /// Permission is known, but answering needs the network.
        case offline
    }

    /// Long identities keep identifying prefixes, the call kind and the trailing action's reach.
    @Test(arguments: Example.allCases, ComponentGalleryAppearance.allCases)
    func retainsTheInvitationAndLaysOutOnlyAuthorizedResponses(_ example: Example, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let portrait = NSImageView(image: DefaultAvatarRenderer.image(DefaultAvatarPalette.pairs[6], side: 20))
        let decline = ActionButtonView()
        decline.attributedTitle = NSAttributedString(string: "Not Now", attributes: [.foregroundColor: NSColor.white])
        decline.bezelStyle = .push
        let join = ActionButtonView()
        join.title = "Join"
        join.bezelStyle = .push
        join.keyEquivalent = "\r"
        let permission: Bool? = example == .checkingPermission ? nil : example != .declineOnly
        if case .allowed = RingAnswerRead(permission) {
            join.isHidden = false
        } else {
            join.isHidden = true
        }
        join.isEnabled = example != .pending && example != .offline
        decline.isEnabled = example != .pending
        let card = RingInvitationCard(
            portrait: portrait, responses: [(decline, { decline.fittingSize.width }), (join, { join.fittingSize.width })],
            identifier: NSUserInterfaceItemIdentifier("ring"),
            bodyFont: .systemFont(ofSize: 15), callerFont: .boldSystemFont(ofSize: 15),
            colours: { _ in (appearance.increasedContrast
                ? NSColor(srgbRed: 0.043, green: 0.31, blue: 0.518, alpha: 1)
                : NSColor(srgbRed: 0.071, green: 0.392, blue: 0.639, alpha: 1), .white) })
        let long = example == .twoLongNames
        let name = long ? "Aster " + String(repeating: "north ", count: 30) : "Aster"
        let account = long ? "Work " + String(repeating: "east ", count: 30) : nil

        // Act
        let status = switch example {
        case .checkingPermission: "Checking permission to join…"
        case .offline: "You’re offline."
        case .declineOnly: "You don’t have permission to join."
        default: nil as String?
        }
        card.showInvitation(caller: name, account: account, kind: "Voice call", status: status, spoken: "Voice call from " + name)
        let bitmap = try #require(ComponentGallery.bitmap(size: RingInvitationMetrics.size, appearance: appearance) { _ in card })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_CALLS_GALLERY"] {
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            let file = "ring-invitation-\(example)-\(appearance.appearance.rawValue).png"
            try png.write(to: URL(filePath: directory, directoryHint: .isDirectory).appending(path: file))
        }

        // Assert
        #expect(bitmap.pixelsWide == Int(RingInvitationMetrics.size.width * 2))
        #expect(bitmap.pixelsHigh == Int(RingInvitationMetrics.size.height * 2))
        #expect(card.sentence.frame.minY > decline.frame.maxY)
        let words = [name, account, "Voice call", status].compactMap { $0 }
        #expect(card.sentence.stringValue == words.joined(separator: "\n"))
        #expect(card.accessibilityLabel() == ["Voice call from " + name, account, status].compactMap { $0 }.joined(separator: " · "))
        #expect(portrait.frame.size == CGSize(width: 20, height: 20))
        #expect(decline.frame.height == 34)
        #expect(join.isHidden == (example == .declineOnly || example == .checkingPermission))
        if join.isHidden {
            #expect(decline.frame.maxX == RingInvitationMetrics.size.width - 16)
        } else {
            #expect(join.frame.maxX == RingInvitationMetrics.size.width - 16)
            #expect(join.frame.minX - decline.frame.maxX == 8)
        }
        #expect(decline.isEnabled == (example != .pending))
        #expect(join.isEnabled == (example != .pending && example != .offline))
    }

    /// The entrance uses the list anchor with or without translation.
    @Test(arguments: [false, true])
    func theInvitationMovesOnlyWhenMotionIsAllowed(_ reduced: Bool) {
        // Arrange
        let anchor = CGPoint(x: 80, y: 44)

        // Act
        let offset = RingInvitationMetrics.entryOffset(reducingMotion: reduced)
        let start = CGPoint(x: anchor.x, y: anchor.y + offset)

        // Assert
        #expect(start == CGPoint(x: 80, y: reduced ? 44 : 32))
    }

    /// Simultaneous cards reserve the established first anchor and their own separate slots.
    @Test func aSecondInvitationDoesNotCoverTheFirst() {
        // Arrange
        let height = (RingInvitationMetrics.size.height + RingInvitationMetrics.anchorGap) * 2

        // Act
        let first = RingInvitationMetrics.stackOffset(slot: 0, height: height, towardLeading: false)
        let second = RingInvitationMetrics.stackOffset(slot: 1, height: height, towardLeading: false)
        let third = RingInvitationMetrics.stackOffset(slot: 2, height: height, towardLeading: true)

        // Assert
        #expect(first == .zero)
        #expect(second == CGPoint(x: 0, y: RingInvitationMetrics.size.height + RingInvitationMetrics.anchorGap))
        #expect(third == CGPoint(x: -RingInvitationMetrics.size.width - RingInvitationMetrics.anchorGap, y: 0))
    }
}
