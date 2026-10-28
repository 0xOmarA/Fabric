import FabricCore
import FabricNotify
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The logout wipe's crash point `notify.afterNotificationWipeBeforeDelete` (PN-S41) is honoured: a `fail` there
/// answers `interrupted`, so the journal stops before the directory leaves its place, as a kill would.
@Suite(.scratchDirectory)
struct NotificationWipeCrashTests {
    /// With `fail` armed at the point, the wipe still removes the account's notifications and answers
    /// `interrupted(removed:)`; without it the same wipe answers `removed`.
    @Test func failAtTheWipesPointAnswersInterruptedAfterTheRemoval() async throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let identifier = try NotificationIdentifier.ledger(
            account: account, storeTag: try StoreTag("a1b2c3d4"), subject: .event(room: try RoomNid(1), event: try EventNid(1)))
        let stopped = DeliveredList([identifier])
        let finished = DeliveredList([identifier])
        let rule = CrashScopeRule(name: "notify.afterNotificationWipeBeforeDelete", match: .every, action: .fail)
        let root = try TestScratch.newFolder(named: "wipe")

        // Act
        let interrupted = await CrashPoints.withRules([rule], world: root) { _ in
            await NotificationWipe(presenter: stopped).removeDelivered(account: account)
        }
        let completed = await CrashPoints.withRules([], world: root) { _ in
            await NotificationWipe(presenter: finished).removeDelivered(account: account)
        }

        // Assert
        #expect(interrupted == .interrupted(removed: 1))
        #expect(await stopped.remaining.isEmpty)
        #expect(completed == .removed(1))
        #expect(await finished.remaining.isEmpty)
    }
}

/// A presenter whose delivered list starts with the given identifiers and loses the ones removed.
private actor DeliveredList: NotificationPresenter {
    /// The delivered identifiers.
    private(set) var remaining: [NotificationIdentifier]

    /// A list holding `identifiers`.
    init(_ identifiers: [NotificationIdentifier]) {
        remaining = identifiers
    }

    /// Authorised.
    func authorization() async -> PresenterAuthorization { .authorized }

    /// Granted.
    func requestAuthorization() async -> AuthorizationRequestOutcome { .granted }

    /// The delivered list.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        remaining.map { DeliveredNotification(identifier: $0, marker: .plain) }
    }

    /// Adds nothing: the wipe never adds.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {}

    /// Removes `identifiers`.
    func remove(_ identifiers: [NotificationIdentifier]) async {
        remaining.removeAll { identifiers.contains($0) }
    }
}
