import FabricCore
import FabricE2EE
import FabricNotify
import FabricRuntime
import FabricStore
import FabricSync
import Testing

/// A ring's Answer and a missed call's Call Back do what their names say (PN 1.8.7): each opens the UI with a URL that
/// carries its action, so the window answers the call or places one; a click on the same notification only opens it.
struct CallButtonResponseTests {
    /// The account.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The ring's destination.
    static let ring = NotificationDestination(account: account, target: .call(room: try! RoomNid(7), invite: try! EventNid(42)))
    /// The missed call's destination.
    static let missed = NotificationDestination(account: account, target: .callBack(room: try! RoomNid(7)))

    /// Answer activates the ring's answer, Call Back the missed call's call back, and the clicks open as before.
    @Test func answerAndCallBackActivateWhatTheyAreNamed() async throws {
        // Arrange
        let identifier = try NotificationIdentifier.ledger(
            account: Self.account, storeTag: try StoreTag("a1b2c3d4"), subject: .ring(room: try RoomNid(7), invite: try EventNid(42)))

        // Act
        let answer = await NotificationResponseRouter.effect(of: .call(Self.ring, .answer), identifier: identifier, resolver: NoCallDestinations())
        let callBack = await NotificationResponseRouter.effect(of: .callBack(Self.missed), identifier: identifier, resolver: NoCallDestinations())
        let ringClick = await NotificationResponseRouter.effect(of: .open(Self.ring), identifier: identifier, resolver: NoCallDestinations())
        let missedClick = await NotificationResponseRouter.effect(of: .open(Self.missed), identifier: identifier, resolver: NoCallDestinations())

        // Assert
        #expect(answer == .activate(.url(ActivationURL(.callAction(Self.ring, .answer)))))
        #expect(callBack == .activate(.url(ActivationURL(.callAction(Self.missed, .callBack)))))
        #expect(ringClick == .activate(.url(ActivationURL(.notification(Self.ring)))))
        #expect(missedClick == .activate(.url(ActivationURL(.notification(Self.missed)))))
    }

    /// The delivered responses decode to those responses: the ring's Answer button, the missed call's Call Back button.
    @Test func buttonsDecodeAsTheirResponses() throws {
        // Arrange
        let identifier = try NotificationIdentifier.ledger(
            account: Self.account, storeTag: try StoreTag("a1b2c3d4"), subject: .ring(room: try RoomNid(7), invite: try EventNid(42)))
        let answer = DeliveredResponse(
            identifier: identifier, category: .known(.ring), action: .action(.answer), activation: .present(ActivationURL(.notification(Self.ring)).text))
        let callBack = DeliveredResponse(
            identifier: identifier, category: .known(.missedCall), action: .action(.callBack),
            activation: .present(ActivationURL(.notification(Self.missed)).text))

        // Act
        let decoded = [NotificationResponse.decode(answer), NotificationResponse.decode(callBack)]

        // Assert
        #expect(decoded == [.response(.call(Self.ring, .answer)), .response(.callBack(Self.missed))])
    }
}

/// A store that resolves nothing: neither button needs it before the window acts.
private struct NoCallDestinations: DestinationResolving {
    /// Nothing.
    func room(_ nid: RoomNid, of account: AccountKey) async -> Resolved<RoomId> { .unresolvable }
    /// Nothing.
    func event(_ nid: EventNid, of account: AccountKey) async -> Resolved<EventId> { .unresolvable }
    /// Public receipts (`m.read`).
    func receiptKind(of account: AccountKey) async -> OwnReceiptKind? { .read }
    /// Nothing.
    func call(invite nid: EventNid, of account: AccountKey) async -> Resolved<RingingCall> { .unresolvable }
    /// Nothing.
    func verificationFlow(_ digest: AlertKeyDigest, of account: AccountKey) async -> Resolved<FlowID> { .unresolvable }
}
