import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import Testing

/// PN-S4's oracle `presentOnceWithSilentUpdates` over a center journal written here: it must accept the silent update
/// a lazy server's late sender name causes (PN 1.7.8, 1.7.10) and still reject every second post, so the system test
/// that reads it fails when the reconciler adds a message twice after a crash.
struct PresentOnceOracleTests {
    /// The first add labels the sender by user ID and alerts; the resolved name comes as a silent update with new
    /// text: one presentation.
    @Test func senderNameResolvedAfterTheAddIsOnePresentation() throws {
        // Arrange
        let adds = try OracleJournal.adds([
            OracleJournal.request(sender: "@bob:fabric.test", alerting: true), OracleJournal.request(sender: "bob", alerting: false),
        ])

        // Act
        let once = adds.presentOnceWithSilentUpdates

        // Assert
        #expect(once)
    }

    /// The inherited revision added again quietly after the crash, with the same text: a second post, though silent.
    @Test func inheritedRevisionAddedAgainQuietlyIsASecondPost() throws {
        // Arrange
        let adds = try OracleJournal.adds([
            OracleJournal.request(sender: "bob", alerting: true), OracleJournal.request(sender: "bob", alerting: false),
        ])

        // Act
        let once = adds.presentOnceWithSilentUpdates

        // Assert
        #expect(!once)
    }

    /// A later add that alerts again is a second post even when its text changed.
    @Test func laterAlertingAddIsASecondPost() throws {
        // Arrange
        let adds = try OracleJournal.adds([
            OracleJournal.request(sender: "@bob:fabric.test", alerting: true), OracleJournal.request(sender: "bob", alerting: true),
        ])

        // Act
        let once = adds.presentOnceWithSilentUpdates

        // Assert
        #expect(!once)
    }

    /// One message under two identifiers is two notifications, however quiet the second.
    @Test func secondIdentifierForTheMessageIsASecondPost() throws {
        // Arrange
        let adds = try OracleJournal.adds([
            OracleJournal.request(sender: "@bob:fabric.test", alerting: true),
            OracleJournal.request(sender: "bob", alerting: false, identifier: OracleJournal.otherIdentifier),
        ])

        // Act
        let once = adds.presentOnceWithSilentUpdates

        // Assert
        #expect(!once)
    }

    /// A single alerting add is one presentation.
    @Test func singleAddIsOnePresentation() throws {
        // Arrange
        let adds = try OracleJournal.adds([OracleJournal.request(sender: "bob", alerting: true)])

        // Act
        let once = adds.presentOnceWithSilentUpdates

        // Assert
        #expect(once)
    }
}

/// Requests of one message notification and the adds an in-memory center journals for them.
private enum OracleJournal {
    /// The message's notification identifier.
    static let identifier = "fab1.0123456789abcdef0123456789abcdef.a1b2c3d4.e.7.42.0"
    /// Another event notification's identifier.
    static let otherIdentifier = "fab1.0123456789abcdef0123456789abcdef.a1b2c3d4.e.7.43.0"

    /// The message's request with `sender` as the title, alerting (sound and active) or silent and passive.
    static func request(sender: String, alerting: Bool, identifier: String = identifier) throws -> PresenterRequest {
        let destination = NotificationDestination(
            account: try AccountKey("0123456789abcdef0123456789abcdef"), target: .event(room: try RoomNid(7), event: try EventNid(42), threadRoot: nil))
        return PresenterRequest(
            identifier: try NotificationIdentifier(identifier), threadIdentifier: "fab1.0123456789abcdef0123456789abcdef.g.7", category: .message,
            content: RenderedNotificationText(title: sender, subtitle: nil, body: "s4 [1]"), sound: alerting ? .standard : .none,
            interruption: alerting ? .active : .passive, activation: ActivationURL(.notification(destination)), relevance: .other, marker: .plain)
    }

    /// The adds of `requests`, journaled in order by one presenter.
    static func adds(_ requests: [PresenterRequest]) throws -> [CenterAdd] {
        let center = SharedNotificationCenter()
        for request in requests {
            try center.append(.add(request, build: BuildStamp(bytes: [1]), presenter: "agent"))
        }
        return try center.state().adds
    }
}
