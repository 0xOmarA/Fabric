import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Notification activations in the composed app role (PN 1.8.7, N17, DESKTOP-10).
///
/// Weaker oracle than PN-S40 itself, which launches the built `Fabric` executable through `NSWorkspace` in the `gui`
/// suite (`AppRoleGuiTests`): here the URL reaches the composition the way `application(_:open:)` hands it over, in
/// process, with the wire offline; what is checked is the same launch path, queue, resolver and window. The scene runs on
/// its manual clock: no timer of the app fires, and a wait that cannot end fails at rest.
@MainActor
@Suite(.scratchDirectory)
struct NotificationActivationTests {
    /// PN-S40 (in process): a click's `x-fabric-open:` URL delivered while the app is still launching, with every
    /// request failing as not connected, opens the clicked event's room after the first frame and shows the event's
    /// row in the timeline, read from the store; the room shown at launch was another one.
    @Test func clickDeliveredAtLaunchOpensTheEventFromTheStoreWithTheNetworkDown() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let lobby = try RoomId("!lobby:fabric.test")
        let target = try RoomId("!target:fabric.test")
        try await scene.join([SceneRoom(room: lobby, name: "Lobby"), SceneRoom(room: target, name: "Target")], in: account.key)
        let messages = (0..<120).map { SceneMessage.text("$m\($0):fabric.test", in: target, body: "message \($0)", at: 1_700_000_100_000 + Int64($0) * 1_000) }
        try await scene.sync(messages, in: account.key)
        let clicked = try EventId("$m10:fabric.test")
        let url = try await scene.activationURL(of: clicked, in: target, account: account.key)
        try await scene.select(lobby, of: account.key)
        let composition = scene.composition()
        composition.prepareWindow()
        await composition.queue.open(urls: [url.text])

        // Act
        let run = scene.launch(composition)
        await scene.settle { scene.milestones.index(of: "eventShown") != nil }
        let shownRows = composition.window?.timeline.displayed.map(\.id) ?? []
        let shownRoom = composition.window?.timeline.model?.room
        let navigated = scene.milestones.milestones.compactMap { milestone -> NavigationRecord? in
            guard case .navigated(let record) = milestone else {
                return nil
            }
            return record
        }
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(navigated == [.event(account.key, target, clicked)])
        #expect(scene.milestones.milestones.contains(.eventShown(room: target, event: clicked)))
        #expect(shownRoom == target)
        #expect(shownRows.contains(.item(.event(clicked))))
        #expect(shownRows.contains(.item(.event(try EventId("$m9:fabric.test")))))
        #expect(scene.activations.count == 1)
        #expect((scene.milestones.index(of: "firstFrame") ?? Int.max) < (scene.milestones.index(of: "navigated") ?? Int.min))
        #expect(end == .quit)
    }

    /// The resolver reads nids back from the store with no network: a room URL opens the room, an event URL the event,
    /// and a nid the store never interned opens the last state rather than a wrong place.
    @Test func storeResolverTurnsNidsIntoDestinationsAndRefusesUnknownOnes() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let room = try RoomId("!resolve:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Resolve")], in: account.key)
        try await scene.sync([.text("$r1:fabric.test", in: room, body: "one", at: 1_700_000_100_000)], in: account.key)
        let eventURL = try await scene.activationURL(of: try EventId("$r1:fabric.test"), in: room, account: account.key)
        let unknown = ActivationURL(
            .notification(NotificationDestination(account: account.key, target: .event(room: try RoomNid(9_999), event: try EventNid(9_999), threadRoot: nil))))
        let resolver = StoreActivationResolver(lookups: StoreDestinationResolver(readers: SceneReaders(scene: scene)))

        // Act
        let resolvedEvent = await resolver.destination(of: eventURL)
        let resolvedUnknown = await resolver.destination(of: unknown)
        let resolvedHealth = await resolver.destination(of: ActivationURL(.healthFix(.agent)))

        // Assert
        #expect(resolvedEvent == .destination(.event(account.key, room, try EventId("$r1:fabric.test"), .main)))
        #expect(resolvedUnknown == .lastState)
        #expect(resolvedHealth == .destination(.settings(.notifications)))
    }
}

extension NotificationActivationTests {
    /// A ring's Answer resolves to answering its call, and a missed call's Call Back to placing a call in its room, while
    /// the clicks on the same notifications open the call and the room as before (K7, K8).
    @Test func callButtonsResolveToWhatTheyDo() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let room = try RoomId("!ring:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Ring")], in: account.key)
        try await scene.sync([.callInvite("$invite:fabric.test", call: "c1", in: room, at: 1_700_000_100_000)], in: account.key)
        let nids = try await scene.read(account.key) { snapshot throws(StoreFailure) -> (RoomNid, EventNid)? in
            guard case .interned(let roomNid) = try snapshot.lookup(room), case .interned(let invite) = try snapshot.lookup(try! EventId("$invite:fabric.test"))
            else {
                return nil
            }
            return (roomNid, invite.nid)
        }
        let (roomNid, inviteNid) = try #require(nids)
        let ring = NotificationDestination(account: account.key, target: .call(room: roomNid, invite: inviteNid))
        let missed = NotificationDestination(account: account.key, target: .callBack(room: roomNid))
        let resolver = StoreActivationResolver(lookups: StoreDestinationResolver(readers: SceneReaders(scene: scene)))

        // Act
        let answer = await resolver.destination(of: ActivationURL(.callAction(ring, .answer)))
        let ringClick = await resolver.destination(of: ActivationURL(.notification(ring)))
        let callBack = await resolver.destination(of: ActivationURL(.callAction(missed, .callBack)))
        let missedClick = await resolver.destination(of: ActivationURL(.notification(missed)))

        // Assert
        let call = try CallID("c1")
        #expect(answer == .destination(.call(account.key, room, call, .answer)))
        #expect(ringClick == .destination(.call(account.key, room, call, .open)))
        #expect(callBack == .destination(.callBack(account.key, room)))
        #expect(missedClick == .destination(.room(account.key, .room(room), via: [])))
    }
}

/// The scene's stores as the resolver reads them.
struct SceneReaders: AccountReaders {
    /// The scene.
    let scene: AppScene

    /// A reader pool of `account`'s store.
    func readers(for account: AccountKey) async -> ReaderLookup {
        let paths = scene.paths
        let custodian = scene.custodian
        guard let pool = try? ReaderPool(store: StoreLocation(root: paths, account: account), connections: ReaderCount(1), profile: .host, sealing: custodian.sealingKey(for: account))
        else {
            return .unavailable
        }
        return .readers(pool)
    }
}
