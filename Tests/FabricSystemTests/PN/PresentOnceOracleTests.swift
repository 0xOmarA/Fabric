import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import Testing

/// PN-S4's oracle `presentOnceWithSilentUpdates` over a center journal written here: it must accept the silent update
/// a lazy server's late sender name causes (PN 1.7.8, 1.7.10) and the quiet re-add in place of a later revision whose
/// add went unrecorded (PN 1.8.3 step 5, CR-W7-12), and still reject every second post, so the system test that reads
/// it fails when the reconciler adds a message twice after a crash (CR-W13-8).
struct PresentOnceOracleTests {
    /// The first add labels the sender by user ID and alerts; the resolved name comes as a silent update with new
    /// text: one presentation.
    @Test func senderNameResolvedAfterTheAddIsOnePresentation() throws {
        // Arrange
        let adds = try OracleJournal.adds([
            OracleJournal.request(sender: "@bob:fabric.test", alerting: true), OracleJournal.request(sender: "bob", alerting: false),
        ])

        // Act
        let once = adds.presentOnceWithSilentUpdates(reaching: .revisions(2))

        // Assert
        #expect(once)
    }

    /// The inherited first revision added again quietly after the crash, with the same text: a second post, though
    /// silent (an owner records a listed revision 1 without an add, PN 1.8.3 step 5).
    @Test func inheritedRevisionAddedAgainQuietlyIsASecondPost() throws {
        // Arrange
        let adds = try OracleJournal.adds([
            OracleJournal.request(sender: "bob", alerting: true), OracleJournal.request(sender: "bob", alerting: false),
        ])

        // Act
        let once = adds.presentOnceWithSilentUpdates(reaching: .revisions(1))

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
        let once = adds.presentOnceWithSilentUpdates(reaching: .revisions(2))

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
        let once = adds.presentOnceWithSilentUpdates(reaching: .revisions(2))

        // Assert
        #expect(!once)
    }

    /// A single alerting add is one presentation.
    @Test func singleAddIsOnePresentation() throws {
        // Arrange
        let adds = try OracleJournal.adds([OracleJournal.request(sender: "bob", alerting: true)])

        // Act
        let once = adds.presentOnceWithSilentUpdates(reaching: .revisions(1))

        // Assert
        #expect(once)
    }

    /// PN-S4's `midLastPass` under `lazy-everywhere`: the row is at revision 2 before any add (the sender's name
    /// resolved after the decision), the app's pass adds it quietly and its quit cuts the pass before the record, and
    /// the next pass finds it listed at a later revision and adds it again quietly, in place, with the same text
    /// (PN 1.8.3 step 5, CR-W7-12): one presentation.
    @Test func unrecordedLaterRevisionAddedAgainQuietlyIsOnePresentation() throws {
        // Arrange
        let adds = try OracleJournal.adds([
            OracleJournal.request(sender: "bob", alerting: false), OracleJournal.request(sender: "bob", alerting: false),
        ])

        // Act
        let once = adds.presentOnceWithSilentUpdates(reaching: .revisions(2))

        // Assert
        #expect(once)
    }

    /// Every pass cut before its record (a crash, a quit's cancel, the last pass's bound) leaves one quiet re-add of
    /// the later revision: still one presentation.
    @Test func laterRevisionAddedAgainByEachCutPassIsOnePresentation() throws {
        // Arrange
        let adds = try OracleJournal.adds([
            OracleJournal.request(sender: "bob", alerting: false), OracleJournal.request(sender: "bob", alerting: false),
            OracleJournal.request(sender: "bob", alerting: false),
        ])

        // Act
        let once = adds.presentOnceWithSilentUpdates(reaching: .revisions(2))

        // Assert
        #expect(once)
    }

    /// The update after an alerting first add went unrecorded and is added again quietly with its text: the re-add of
    /// revision 2 (step 5's update case), one presentation.
    @Test func unrecordedUpdateAddedAgainQuietlyIsOnePresentation() throws {
        // Arrange
        let adds = try OracleJournal.adds([
            OracleJournal.request(sender: "@bob:fabric.test", alerting: true), OracleJournal.request(sender: "bob", alerting: false),
            OracleJournal.request(sender: "bob", alerting: false),
        ])

        // Act
        let once = adds.presentOnceWithSilentUpdates(reaching: .revisions(2))

        // Assert
        #expect(once)
    }

    /// Revision 1 found listed and added again, and only then updated: the repeat is revision 1's, a second post,
    /// though the row reached revision 2.
    @Test func firstRevisionAddedAgainBeforeAnUpdateIsASecondPost() throws {
        // Arrange
        let adds = try OracleJournal.adds([
            OracleJournal.request(sender: "@bob:fabric.test", alerting: true),
            OracleJournal.request(sender: "@bob:fabric.test", alerting: false), OracleJournal.request(sender: "bob", alerting: false),
        ])

        // Act
        let once = adds.presentOnceWithSilentUpdates(reaching: .revisions(2))

        // Assert
        #expect(!once)
    }

    /// Revision 1 added again quietly, in place, after revision 2's update: an older revision added after a newer one,
    /// which step 5 never does (its quiet re-add repeats only the latest text), so a second post though the row
    /// reached revision 2 and the repeat is not next to the first add.
    @Test func firstRevisionAddedAgainAfterAnUpdateIsASecondPost() throws {
        // Arrange
        let adds = try OracleJournal.adds([
            OracleJournal.request(sender: "@bob:fabric.test", alerting: true), OracleJournal.request(sender: "bob", alerting: false),
            OracleJournal.request(sender: "@bob:fabric.test", alerting: false),
        ])

        // Act
        let once = adds.presentOnceWithSilentUpdates(reaching: .revisions(2))

        // Assert
        #expect(!once)
    }

    /// A message whose row the store no longer holds is judged strictly: a repeated text is a second post.
    @Test func repeatedTextWithoutAStoreRowIsASecondPost() throws {
        // Arrange
        let adds = try OracleJournal.adds([
            OracleJournal.request(sender: "bob", alerting: false), OracleJournal.request(sender: "bob", alerting: false),
        ])

        // Act
        let once = adds.presentOnceWithSilentUpdates(reaching: .noRow)

        // Assert
        #expect(!once)
    }

    /// The store's revisions are looked up by the message's own identifier: another row at revision 2 does not let
    /// this revision-1 row's repeat pass.
    @Test func revisionIsReadForTheMessagesOwnIdentifier() throws {
        // Arrange
        let adds = try OracleJournal.adds([
            OracleJournal.request(sender: "bob", alerting: true), OracleJournal.request(sender: "bob", alerting: false),
        ])
        let revisions = PresentedRevisions(byIdentifier: [OracleJournal.identifier: 1, OracleJournal.otherIdentifier: 2])

        // Act
        let once = adds.presentOnceWithSilentUpdates(in: revisions)

        // Assert
        #expect(!once)
    }

    /// The same journal is one presentation once the store shows the message's own row at revision 2.
    @Test func laterRevisionInTheStoreAllowsTheQuietReAdd() throws {
        // Arrange
        let adds = try OracleJournal.adds([
            OracleJournal.request(sender: "bob", alerting: true), OracleJournal.request(sender: "bob", alerting: false),
        ])
        let revisions = PresentedRevisions(byIdentifier: [OracleJournal.identifier: 2, OracleJournal.otherIdentifier: 1])

        // Act
        let once = adds.presentOnceWithSilentUpdates(in: revisions)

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
