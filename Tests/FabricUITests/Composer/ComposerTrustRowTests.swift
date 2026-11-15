import AppKit
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Testing

/// The composer's trust row (DESIGN.md 3.11.8, 3.14.6): what an encrypted conversation says about the trust of the people
/// in it, at the top of the message box for as long as it holds. A changed identity comes first and offers Review
/// Devices…; devices their owner has not verified say what the user can do and offer no button (only the owner can verify
/// them); a quiet conversation shows no row. The words carry every warning: the shield is `metaText`, never a colour
/// alone, and VoiceOver reads the sentence and the link.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ComposerTrustRowTests {
    /// Alice, whose identity changed.
    static let alice = try! UserId("@alice:example.org")
    /// Bob, with devices he has not verified.
    static let bob = try! UserId("@bob:example.org")
    /// Carol.
    static let carol = try! UserId("@carol:example.org")

    /// The sentence with the isolation marks names are wrapped in taken out.
    static func plain(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }

    /// A conversation where Bob has one device he has not verified shows the row above the box, saying so and what to do,
    /// with no button; VoiceOver reads the sentence as static text, and the shield is no element and no red.
    @Test func aDeviceItsOwnerHasNotVerifiedIsSaidAboveTheBoxWithWhatToDo() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, formatting: false)
        let window = ComposerSurfaceBehaviourTests.window()
        window.contentView?.addSubview(surface)
        let quietRows = surface.fillRows

        // Act
        surface.showTrust(ConversationTrust(changed: [], unsigned: [UnsignedDevicesOwner(user: Self.bob, name: UserText("Bob"), devices: 1)]))
        ComposerSurfaceTests.lay(surface)

        // Assert
        let row = surface.trustRow
        #expect(quietRows.isEmpty)
        #expect(surface.fillRows.count == 1)
        guard case .trust = surface.fillRows.first else {
            Issue.record("the trust row is not the box's first band: \(surface.fillRows)")
            return
        }
        #expect(!row.isHidden)
        #expect(row.frame.height == surface.fillRows[0].height)
        #expect(Self.plain(row.sentence.stringValue) == "Bob has a device they haven't verified, so it can't read what you send here. Ask them to verify it.")
        #expect(row.sentence.accessibilityLabel() == row.sentence.stringValue)
        #expect(row.sentence.accessibilityRole() == .staticText)
        #expect(row.review.isHidden)
        #expect(row.sentence.frame.maxX <= row.bounds.maxX)
    }

    /// A changed identity comes before devices nobody verified: the row says Alice's identity changed and that messages
    /// wait, offers Review Devices… as a link VoiceOver reads, and Review Devices… asks the host once.
    @Test func aChangedIdentityComesFirstAndReviewDevicesAsksTheHost() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, formatting: false)
        var reviews = 0
        surface.reviewDevices = { reviews += 1 }

        // Act
        surface.showTrust(
            ConversationTrust(
                changed: [HeldPerson(user: Self.alice, name: UserText("Alice"), verified: true)],
                unsigned: [UnsignedDevicesOwner(user: Self.bob, name: UserText("Bob"), devices: 2)]))
        ComposerSurfaceTests.lay(surface)
        let row = surface.trustRow
        _ = row.review.sendAction(row.review.action, to: row.review.target)

        // Assert
        #expect(
            Self.plain(row.sentence.stringValue)
                == "Alice's identity changed. Messages you send here wait until you verify them again or choose Send Anyway.")
        #expect(!row.review.isHidden)
        #expect(row.review.title == "Review Devices…")
        #expect(row.review.accessibilityRole() == .link)
        #expect(row.review.frame.minX >= row.sentence.frame.maxX)
        #expect(reviews == 1)
    }

    /// The row goes when its cause goes: a conversation that turns quiet shows no row and no band.
    @Test func theRowGoesWhenTheConversationTurnsQuiet() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, formatting: false)
        surface.showTrust(ConversationTrust(changed: [], unsigned: [UnsignedDevicesOwner(user: Self.bob, name: UserText("Bob"), devices: 1)]))
        ComposerSurfaceTests.lay(surface)
        let shown = surface.fillRows.count

        // Act
        surface.showTrust(.quiet)
        ComposerSurfaceTests.lay(surface)

        // Assert
        #expect(shown == 1)
        #expect(surface.fillRows.isEmpty)
        #expect(surface.trustRow.isHidden)
    }

    /// The words name one person by name, two by both names and more by their count, for both statements, and count a
    /// person's devices; a quiet conversation has no words.
    @Test func theWordsNameOneOrTwoPeopleAndCountMore() {
        // Arrange
        let people = [(Self.alice, "alice"), (Self.bob, "bob"), (Self.carol, "carol")]
        let changed = people.map { HeldPerson(user: $0.0, name: UserText($0.1), verified: false) }
        let unsigned = people.map { UnsignedDevicesOwner(user: $0.0, name: UserText($0.1), devices: 1) }

        // Act
        let words = [
            ComposerTrustCopy(ConversationTrust(changed: Array(changed.prefix(2)), unsigned: [])),
            ComposerTrustCopy(ConversationTrust(changed: changed, unsigned: [])),
            ComposerTrustCopy(ConversationTrust(changed: [], unsigned: [UnsignedDevicesOwner(user: Self.bob, name: UserText("bob"), devices: 3)])),
            ComposerTrustCopy(ConversationTrust(changed: [], unsigned: Array(unsigned.prefix(2)))),
            ComposerTrustCopy(ConversationTrust(changed: [], unsigned: unsigned)),
        ].map { $0.map { Self.plain($0.sentence) } }

        // Assert
        #expect(
            words == [
                "alice and bob changed identity. Messages you send here wait until you verify them again or choose Send Anyway.",
                "3 people here changed identity. Messages you send here wait until you verify them again or choose Send Anyway.",
                "bob has 3 devices they haven't verified, so those devices can't read what you send here. Ask them to verify the devices.",
                "alice and bob have devices they haven't verified, so those devices can't read what you send here. Ask them to verify the devices.",
                "3 people here have devices they haven't verified, so those devices can't read what you send here. Ask them to verify the devices.",
            ])
        #expect(ComposerTrustCopy(.quiet) == nil)
    }
}
