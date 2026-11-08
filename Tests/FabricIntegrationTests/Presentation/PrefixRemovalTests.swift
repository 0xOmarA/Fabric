import FabricCore
import FabricNotify
import FabricStore
import FabricStrings
import FabricTestDoubles
import FabricTestScratchTesting
import Testing

/// The two removers that are not an owner (PN 1.8.5): the logout wipe removes every identifier of one account,
/// the prefix sweep every identifier of an account no process may own; neither touches health notices, other
/// accounts or identifiers that name no account (PN-S41 unit part; R3-NOTIFICATIONS-10, R3-NOTIFICATIONS-11).
@Suite(.scratchDirectory, .scenarioAudit)
struct PrefixRemovalTests {
    /// Accounts by standing.
    static let unregistered = try! AccountKey("00000000000000000000000000000001")
    /// An account some process may own.
    static let active = try! AccountKey("00000000000000000000000000000002")
    /// An account in a stage no process may own.
    static let retired = try! AccountKey("00000000000000000000000000000003")
    /// An account whose stage this build cannot read.
    static let unknown = try! AccountKey("00000000000000000000000000000004")

    /// An identifier of `account` with store tag `tag` and event `event`.
    static func identifier(_ account: AccountKey, tag: String = "a1b2c3d4", event: Int64) throws -> NotificationIdentifier {
        try NotificationIdentifier.ledger(account: account, storeTag: try StoreTag(tag), subject: .event(room: try RoomNid(1), event: try EventNid(event)))
    }

    /// A center holding a notification of each identifier, plus a health notice of each scope.
    static func center(holding identifiers: [NotificationIdentifier]) async throws -> SharedNotificationCenter {
        let center = SharedNotificationCenter()
        let presenter = RecordingPresenter(center: center, build: BuildStamp(bytes: [1]), label: "seed")
        let renderer = NotificationTextRenderer(resolver: L10nResolver(translations: [:]))
        for identifier in identifiers {
            let request = PresenterRequest(
                identifier: identifier, threadIdentifier: "t", category: .message,
                content: RenderedNotificationText(title: "title", subtitle: nil, body: "body"), sound: .none, interruption: .passive,
                activation: ActivationURL(.healthFix(.agent)), relevance: .other, marker: .plain)
            try await presenter.add(request)
        }
        for scope in [HealthScope.agent, .account(unregistered), .account(retired)] {
            let notice = HealthNotice(scope: scope, problem: try HealthProblemCode("syncStalled"), text: .agentPaused)
            try await presenter.add(try notice.request(renderer: renderer, alerting: .alert))
        }
        return center
    }

    /// The sweep removes the identifiers of the unregistered and the retired account, whatever their store tag, and
    /// keeps the active and unknown accounts', the health notices and a foreign identifier.
    @Test func prefixSweepRemovesOnlyTheAccountsIdentifiers() async throws {
        // Arrange
        let swept = [
            try Self.identifier(Self.unregistered, event: 1), try Self.identifier(Self.unregistered, tag: "ffff0000", event: 2),
            try Self.identifier(Self.retired, event: 3),
        ]
        let kept = [try Self.identifier(Self.active, event: 4), try Self.identifier(Self.unknown, event: 5), try NotificationIdentifier("fab1.other.shape")]
        let center = try await Self.center(holding: swept + kept)
        let presenter = RecordingPresenter(center: center, build: BuildStamp(bytes: [2]), label: "agent")
        let standings: [AccountKey: RegistryStanding] = [Self.active: .mayBeOwned, Self.retired: .cannotBeOwned, Self.unknown: .unrecognizedStage]

        // Act
        let removed = await PrefixSweep(presenter: presenter).run(standings: standings)
        let remaining = try center.state().delivered.map(\.request.identifier)

        // Assert
        #expect(Set(removed) == Set(swept))
        #expect(Set(remaining) == Set(kept + [try NotificationIdentifier.health(.agent), try .health(.account(Self.unregistered)), try .health(.account(Self.retired))]))
    }

    /// The wipe removes every identifier of the account, in every store tag, keeps other accounts' and the health
    /// notices, and a repeat after a kill removes nothing more.
    @Test func notificationWipeLeavesNoIdentifierOfTheAccount() async throws {
        // Arrange
        let wiped = [try Self.identifier(Self.retired, event: 1), try Self.identifier(Self.retired, tag: "0badf00d", event: 2)]
        let other = try Self.identifier(Self.active, event: 3)
        let center = try await Self.center(holding: wiped + [other])
        let wipe = NotificationWipe(presenter: RecordingPresenter(center: center, build: BuildStamp(bytes: [1]), label: "journal"))

        // Act
        let first = await wipe.removeDelivered(account: Self.retired)
        let repeated = await wipe.removeDelivered(account: Self.retired)
        let remaining = try center.state().delivered.map(\.request.identifier)

        // Assert
        #expect(first == .removed(2))
        #expect(repeated == .removed(0))
        #expect(!remaining.contains { $0.rawValue.hasPrefix(NotificationIdentifier.accountPrefix(Self.retired)) })
        #expect(remaining.contains(other))
        #expect(remaining.contains(try NotificationIdentifier.health(.account(Self.retired))))
    }

    /// Health notices live under `fab1.h.`: the account's reconciler, its wipe and the sweep leave a delivered notice
    /// of that very account in place, and its identifier matches no account prefix.
    @Test func healthNoticesUseTheirOwnPrefix() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        let notice = HealthNotice(scope: .account(PosterFixture.account), problem: try HealthProblemCode("posterStalled"), text: .agentPaused)
        let renderer = NotificationTextRenderer(resolver: L10nResolver(translations: [:]))
        try await fixture.presenter.add(try notice.request(renderer: renderer, alerting: .alert))
        let identifier = try NotificationIdentifier.health(.account(PosterFixture.account))

        // Act
        let pass = try await fixture.reconciler.pass()
        await NotificationWipe(presenter: fixture.presenter).removeDelivered(account: PosterFixture.account)
        await PrefixSweep(presenter: fixture.presenter).run(standings: [:])
        let delivered = try fixture.center.state().delivered

        // Assert
        #expect(identifier.rawValue == "fab1.h.\(PosterFixture.account.rawValue)")
        #expect(!identifier.rawValue.hasPrefix(NotificationIdentifier.accountPrefix(PosterFixture.account)))
        #expect(pass.plan?.removals.isEmpty == true)
        #expect(delivered.map(\.request.identifier) == [identifier])
        #expect(delivered.first?.request.marker == .healthNotice(notice.tag))
        #expect(delivered.first?.request.category == .health)
        await fixture.release()
    }
}
