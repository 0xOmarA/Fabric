import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCallMedia
import FabricCore
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import FabricWork
import ScreenCaptureKit
import Testing

/// ES 1.4.7's v1.2 gate for a guest's state writes and calls through the production window (N03, CR-W12-74):
/// `guest_access.md` lists `PUT /rooms/{roomId}/state` for guests only from v1.2 and lets them send event types other
/// than `m.room.message` (the `m.call.*` events) only from v1.2, so Room Info's settings, `/myroomnick` and the call
/// commands follow the stored server facts. Each test composes the app from its production composition root over a
/// scratch store whose server facts advertise v1.1 or v1.2; a member on v1.1 is the control.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct GuestStateWriteGateCompositionTests {
    /// Room › Room Info's settings form is read-only for a guest on v1.1: saving a new name changes nothing and records no
    /// state write. A guest on v1.2 and a member on v1.1 save it, as one `sync.setState` intent.
    @Test(arguments: [StateWriteGateCase.guestOnOne, .guestOnTwo, .memberOnOne])
    func roomInfoSettingsFollowTheGuestStateWriteGate(_ entry: StateWriteGateCase) async throws {
        // Arrange
        let open = try await Self.launch(entry)
        open.session.open(open.rooms[0], origin: .keyboard)
        open.window.perform(.roomInfo)
        await open.commandsSettled()
        guard case .form(let model)? = (open.window.inspector.shown as? RoomInfoController)?.settings, case .editing(let current) = model.state else {
            Issue.record("Room Info shows no settings form")
            await open.close()
            return
        }
        let renamed = RoomSettings(
            name: "Renamed", topic: current.topic, joinRule: current.joinRule, history: current.history, encrypted: current.encrypted, guests: current.guests)

        // Act
        let availability = model.changeAvailability
        model.save(renamed)
        let afterSave = model.state
        let states =
            afterSave == .saving(done: [], remaining: 1)
            ? try await open.payloads(of: SetStateKind.self, count: 1, orOnceEnded: { await model.settled() }).count : 0
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(availability == (entry.offered ? .offered : .needsFullAccount))
        #expect(afterSave == (entry.offered ? .saving(done: [], remaining: 1) : .editing(current)))
        #expect(kinds.contains(SetStateKind.id.rawValue) == entry.offered)
        #expect(states == (entry.offered ? 1 : 0))
    }

    /// `/myroomnick` (the own `m.room.member` event sent again) stays in a guest's composer on v1.1 with the explanation
    /// and never reaches the window; a guest on v1.2 and a member on v1.1 hand it to the window, which empties the field.
    @Test(arguments: [StateWriteGateCase.guestOnOne, .guestOnTwo, .memberOnOne])
    func roomNickFollowsTheGuestStateWriteGate(_ entry: StateWriteGateCase) async throws {
        // Arrange
        let open = try await Self.launch(entry)
        await open.openRoom(open.rooms[0])

        // Act
        await open.sendInComposer("/myroomnick Me")
        let kept = open.window.pane.composer?.textView.string
        let told = open.scene.prompts.informations
        let carriedOut = open.window.statistics.slashCommands
        await open.close()

        // Assert
        #expect(kept == (entry.offered ? "" : "/myroomnick Me"))
        #expect(told == (entry.offered ? [] : [GuestCopy.needsFullAccount(.setRoomNickname)]))
        #expect(carriedOut == (entry.offered ? 1 : 0))
    }

    /// Start Voice Call and Start Video Call are offered in a one-to-one room to a guest on v1.2 and a member on v1.1, and
    /// not to a guest on v1.1 (DESIGN 3.29's placing fact includes `placeCall`).
    @Test(arguments: [StateWriteGateCase.guestOnOne, .guestOnTwo, .memberOnOne])
    func callCommandsFollowTheGuestVersionGate(_ entry: StateWriteGateCase) async throws {
        // Arrange
        let open = try await Self.launch(entry)
        open.session.open(open.rooms[0], origin: .keyboard)
        await open.scene.settle { open.session.callPeer != .unknown && open.window.conversation != .none }
        let peer = open.session.callPeer

        // Act
        let offered = [open.window.canPerform(.startVoiceCall), open.window.canPerform(.startVideoCall)]
        await open.close()

        // Assert
        #expect(peer == .known(open.rooms[0], .user(AppScene.alice)))
        #expect(offered == [entry.offered, entry.offered])
    }

    /// A guest on v1.1 that asks the account's calls for a voice call, a video call or a call placed by sharing a
    /// registered screen in a one-to-one room is refused before anything is prepared: no media session, no capture
    /// plan, no `sync.sendRoomEvent` intent and no live call.
    @Test func aGuestOnVersionOnePointOnePlacesNoCallAndSendsNothing() async throws {
        // Arrange
        let open = try await Self.launch(.guestOnOne)
        let calls = open.session.calls
        let room = open.rooms[0]
        let selection = calls.registerScreenContent(PickedScreenContent(SCContentFilter()))

        // Act
        let outcomes = [await calls.start(.voice, in: room), await calls.start(.video, in: room), await calls.startScreenShare(selection, in: room)]
        let plans = open.scene.callMedia.engine.plans
        let prepared = open.scene.callMedia.engine.prepared
        let live = calls.live
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(outcomes == [.needsFullAccount, .needsFullAccount, .needsFullAccount])
        #expect(plans.isEmpty)
        #expect(prepared.isEmpty)
        #expect(live.isEmpty)
        #expect(kinds.contains(SendRoomEventKind.id.rawValue) == false)
    }

    /// Launches the window over one room of the account's user and Alice, for the account and server facts of `entry`,
    /// and runs until the session's capabilities read those facts.
    static func launch(_ entry: StateWriteGateCase) async throws -> OpenWindow {
        let facts = try MediaEndpointCompositionTests.facts(versions: entry.versions)
        let open = try await OpenWindow.launch(rooms: 1, access: entry.access) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        await open.scene.settle { open.session.capabilities.current.versions == facts.versions }
        return open
    }
}

/// One account and server of the state-write gate tests, with whether the window offers it state writes and calls.
struct StateWriteGateCase: Sendable, CustomTestStringConvertible {
    /// A guest on a server advertising only v1.1.
    static let guestOnOne = StateWriteGateCase(access: .guest, versions: ["v1.1"], offered: false)
    /// A guest on a server advertising v1.2.
    static let guestOnTwo = StateWriteGateCase(access: .guest, versions: ["v1.1", "v1.2"], offered: true)
    /// A member on a server advertising only v1.1.
    static let memberOnOne = StateWriteGateCase(access: .member, versions: ["v1.1"], offered: true)

    /// The account's access.
    let access: TokenAccess
    /// The versions the server advertises.
    let versions: [String]
    /// Whether state writes and calls are offered.
    let offered: Bool

    /// The case, for the test's name.
    var testDescription: String {
        "\(access == .guest ? "guest" : "member") on \(versions.last ?? "")"
    }
}
