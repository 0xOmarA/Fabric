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
    }

    /// Long identities keep identifying prefixes, the call kind and the trailing action's reach.
    @Test(arguments: Example.allCases, ComponentGalleryAppearance.allCases)
    func retainsTheInvitationAndLaysOutOnlyAuthorizedResponses(_ example: Example, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let portrait = NSView()
        let decline = ActionButtonView()
        decline.title = "Not Now"
        let join = ActionButtonView()
        join.title = "Join"
        let permission: Bool? = example == .checkingPermission ? nil : example != .declineOnly
        if case .allowed = RingAnswerRead(permission) {
            join.isHidden = false
        } else {
            join.isHidden = true
        }
        join.isEnabled = example != .pending
        decline.isEnabled = example != .pending
        let card = RingInvitationCard(
            portrait: portrait, responses: [(decline, { decline.fittingSize.width }), (join, { join.fittingSize.width })],
            identifier: NSUserInterfaceItemIdentifier("ring"),
            bodyFont: .systemFont(ofSize: 15), callerFont: .boldSystemFont(ofSize: 15),
            colours: { _ in (.systemBlue, .white) })
        let long = example == .twoLongNames
        let name = long ? "Aster " + String(repeating: "north ", count: 30) : "Aster"
        let account = long ? "Work " + String(repeating: "east ", count: 30) : nil

        // Act
        card.showInvitation(caller: name, account: account, spoken: "Voice call from " + name) { $0 + " is inviting you to a voice call" }
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 244, height: 124), appearance: appearance) { _ in card })

        // Assert
        #expect(bitmap.pixelsWide == 488 && bitmap.pixelsHigh == 248)
        #expect(card.sentence.frame.maxY == 112)
        #expect(card.sentence.frame.minY > 50)
        #expect(card.sentence.maximumNumberOfLines == 2)
        #expect(card.sentence.stringValue.contains("is inviting you to a voice call"))
        #expect(card.accessibilityLabel() == "Voice call from " + name)
        #expect(portrait.frame.size == CGSize(width: 20, height: 20))
        #expect(decline.frame.height == 34)
        #expect(join.isHidden == (example == .declineOnly || example == .checkingPermission))
        if long {
            #expect(card.sentence.stringValue.hasPrefix("A"))
            #expect(card.sentence.stringValue.contains(" · W"))
            #expect(card.sentence.stringValue.contains("…"))
            #expect(!card.sentence.stringValue.contains(name))
        }
        if join.isHidden {
            #expect(decline.frame.maxX == 228)
        } else {
            #expect(join.frame.maxX == 228)
            #expect(join.frame.minX - decline.frame.maxX == 8)
        }
        #expect(decline.isEnabled == (example != .pending))
    }

    /// Simultaneous cards reserve the established first anchor and their own separate slots.
    @Test func aSecondInvitationDoesNotCoverTheFirst() {
        // Arrange
        let height: CGFloat = 300

        // Act
        let first = RingInvitationMetrics.stackOffset(slot: 0, height: height, towardLeading: false)
        let second = RingInvitationMetrics.stackOffset(slot: 1, height: height, towardLeading: false)
        let third = RingInvitationMetrics.stackOffset(slot: 2, height: height, towardLeading: true)

        // Assert
        #expect(first == .zero)
        #expect(second == CGPoint(x: 0, y: 132))
        #expect(third == CGPoint(x: -252, y: 0))
    }
}
