import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The `verificationRequest` alert of a request EI took in (PN 1.7.3, 1.7.10; EI 1.24): it lasts as long as the
/// request's prompt, the earlier of its timestamp plus 10 minutes and its receipt plus 2 minutes, and says whether the
/// request offers a method Fabric supports. EI's service writes the flows through the production alert sources. Weaker
/// oracle: Fabric's own ledger.
@Suite(.scratchDirectory)
struct VerificationPromptAlertTests {
    /// The requesting user.
    static let bob = try! UserId("@bob:example.org")
    /// The homeserver's time when the request arrives.
    static let start = ServerInstant(milliseconds: 1_700_000_000_000)

    /// A request received the moment it was sent is shown until its receipt plus 2 minutes and withdrawn then, before
    /// EI commits the flow's timeout.
    @Test func verificationRequestAlertWithdrawnAtThePromptDeadline() async throws {
        // Arrange
        let fixture = try await AlertFixture.make()
        fixture.homeserver.set(Self.start)
        let service = try Self.service(fixture)
        let request = Self.request("t1", device: "BOBDEV", methods: ["m.sas.v1"])

        // Act
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try service.receive(toDevice: .request, sender: Self.bob, content: request, in: &txn)
        }
        let received = try await fixture.view(.verificationFlow("t1"))
        fixture.homeserver.set(Self.start.advanced(by: .milliseconds(119_999)))
        try await fixture.flow(TestFlow.request("tick-1", from: Self.bob, device: nil, expiresAt: Self.start).initiatedHere())
        let justBefore = try await fixture.view(.verificationFlow("t1"))
        fixture.homeserver.set(Self.start.advanced(by: .seconds(120)))
        try await fixture.flow(TestFlow.request("tick-2", from: Self.bob, device: nil, expiresAt: Self.start).initiatedHere())
        let atDeadline = try await fixture.view(.verificationFlow("t1"))
        await fixture.release()

        // Assert
        let text = NotificationText.verificationRequest(account: AccountLabel(user: AlertFixture.me), requester: .user(.userId(Self.bob)), supportedMethod: true)
        #expect(received == AlertView(state: .shown, live: [text]))
        #expect(justBefore.state == .shown)
        #expect(atDeadline.state == .withdrawn)
    }

    /// A request offering only a method Fabric does not run is announced with `supportedMethod` false, for W14.14's
    /// Ignore-only category; one offering SAS with true.
    @Test func alertOfARequestWithoutSupportedMethodCarriesIt() async throws {
        // Arrange
        let fixture = try await AlertFixture.make()
        fixture.homeserver.set(Self.start)
        let service = try Self.service(fixture)
        let unsupported = Self.request("t1", device: "BOBDEV", methods: ["m.unknown.v1"])
        let supported = Self.request("t2", device: "BOBPHONE", methods: ["m.sas.v1"])

        // Act
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try service.receive(toDevice: .request, sender: Self.bob, content: unsupported, in: &txn)
            try service.receive(toDevice: .request, sender: Self.bob, content: supported, in: &txn)
        }
        let unsupportedView = try await fixture.view(.verificationFlow("t1"))
        let supportedView = try await fixture.view(.verificationFlow("t2"))
        await fixture.release()

        // Assert
        let label = AccountLabel(user: AlertFixture.me)
        #expect(unsupportedView.live == [.verificationRequest(account: label, requester: .user(.userId(Self.bob)), supportedMethod: false)])
        #expect(supportedView.live == [.verificationRequest(account: label, requester: .user(.userId(Self.bob)), supportedMethod: true)])
    }

    /// EI's verification service over the fixture's store and homeserver clock, its share waits bounded on manual clocks
    /// nothing advances.
    private static func service(_ fixture: AlertFixture) throws -> VerificationService {
        var kinds = fixture.kinds
        try kinds.register(QueryKeysKind(device: AlertFixture.device, sender: RefusingSender()))
        let clock = FixtureHomeserverTime(clock: fixture.homeserver)
        let release = BlockedSendRelease(
            context: EncryptionContext(
                device: AlertFixture.device, facts: UnknownRoomFacts(), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: clock, time: ManualTimeSource().timeSource),
            kinds: kinds)
        return VerificationService(
            device: AlertFixture.device, creator: IntentCreator(kinds: kinds), clock: clock, room: UnavailableRoomTransport(), release: release)
    }

    /// Bob's to-device request `id` from `device` offering `methods`, sent at `start`.
    private static func request(_ id: String, device: String, methods: [String]) -> JSONValue {
        [
            "from_device": .string(device), "methods": .array(methods.map { .string($0) }), "timestamp": .number(JSONNumber(start.milliseconds)),
            "transaction_id": .string(id),
        ]
    }
}

/// The fixture's homeserver clock as EI reads it.
private struct FixtureHomeserverTime: FabricE2EE.HomeserverClock {
    /// The fixture's clock.
    let clock: ControlledHomeserverClock

    /// The time the test set.
    func now() -> Knowledge<ServerInstant> {
        clock.now
    }
}

/// Room facts no room has yet: the requests of these tests travel by to-device messages, and no verification releases
/// a blocked send.
private struct UnknownRoomFacts: RoomFactsSource {
    /// Unknown.
    func encryption(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        .unknown
    }

    /// Unknown.
    func encryption(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        .unknown
    }

    /// Unknown.
    func recipients(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<ShareRecipients> {
        .unknown(.notYetLoaded)
    }

    /// Unknown.
    func historyVisibility(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<HistoryVisibility> {
        .unknown(.notYetLoaded)
    }

    /// Unknown.
    func ownMembership(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<OwnRoomMembership> {
        .unknown(.notYetLoaded)
    }

    /// No refresh: these fixed facts never leave a room waiting for one.
    func pendingStateRefresh(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentID? {
        nil
    }
}
