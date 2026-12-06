import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricUI
import Testing

/// Slack's member hover card over a message's picture (`ProfileHoverCard`): resting on the picture for the tooltip
/// delay asks the app for the card, leaving first asks for nothing, and the card's buttons follow whose it is.
///
/// The delays are the injected `schedule`, so no test waits on a clock; no card reaches the screen.
@MainActor
@Suite(.serialized)
struct ProfileHoverCardTests {
    /// The timeline the pictures are in.
    static let timeline = TimelineKey(account: try! AccountKey("0123456789abcdef0123456789abcdef"), room: try! RoomId("!room:fabric.test"), thread: .main)
    /// The person whose picture it is.
    static let zoe = try! UserId("@zoe:fabric.test")

    /// A hover card whose delays wait until `passDelays`, and the people it was asked to show.
    @MainActor
    final class Scene {
        let cards = ProfileHoverCard.shared
        let picture = NSView(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
        var waits: [@MainActor () -> Void] = []
        var revealed: [UserId] = []

        init() {
            cards.close()
            cards.schedule = { [unowned self] _, action in self.waits.append(action) }
            cards.reveal = { [unowned self] user, _, _ in self.revealed.append(user) }
        }

        /// Every delay asked for so far passes.
        func passDelays() {
            let due = waits
            waits = []
            for action in due { action() }
        }

        func close() {
            cards.close()
            cards.reveal = nil
        }
    }

    /// A card of `content` as the hover card builds it.
    static func card(_ content: ProfileCardContent) -> ProfileCardController {
        let card = ProfileCardController(content: content, hover: true) { _ in }
        _ = card.view
        return card
    }

    /// Resting on the picture asks for its person's card once the delay has passed.
    @Test func restingOnThePictureAsksForTheCardAfterTheDelay() {
        // Arrange
        let scene = Scene()
        defer { scene.close() }

        // Act
        scene.cards.rest(on: scene.picture, person: Self.zoe, in: Self.timeline)
        let early = scene.revealed
        scene.passDelays()

        // Assert
        #expect(early.isEmpty, "the card was asked for before the delay")
        #expect(scene.revealed == [Self.zoe])
    }

    /// Leaving the picture before the delay has passed asks for nothing.
    @Test func leavingFirstAsksForNothing() {
        // Arrange
        let scene = Scene()
        defer { scene.close() }

        // Act
        scene.cards.rest(on: scene.picture, person: Self.zoe, in: Self.timeline)
        scene.cards.leave(scene.picture)
        scene.passDelays()
        scene.passDelays()

        // Assert
        #expect(scene.revealed.isEmpty)
        #expect(scene.cards.owner == nil)
    }

    /// The user's own card offers Set a status and Upload Photo and names no user ID; anyone else's offers Message alone.
    @Test func theButtonsFollowWhoseCardItIs() {
        // Arrange
        let own = ProfileCardContent(
            name: "Omar", userID: "@omar:fabric.test", avatar: .person("@omar:fabric.test"), isVerified: false, presence: .online, status: nil,
            localTime: nil, offersMessage: false, isYou: true, role: "Admin")
        let other = ProfileCardContent(
            name: "Zoe", userID: "@zoe:fabric.test", avatar: .person("@zoe:fabric.test"), isVerified: false, presence: .away, status: nil,
            localTime: nil, offersMessage: true)

        // Act
        let ownCard = Self.card(own)
        let otherCard = Self.card(other)

        // Assert
        #expect(ownCard.buttons.map(\.command) == [.setStatus, .uploadPhoto])
        #expect(otherCard.buttons.map(\.command) == [.message])
        #expect(ownCard.photoTop > otherCard.photoTop, "the role strip did not push the photo down")
    }
}
