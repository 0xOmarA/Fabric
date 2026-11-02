import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricUI
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricWork
import Foundation

/// Fabric's own actions in the design corpus (DESIGN.md 5.2 "Fabric's composer", "Fabric's own actions", "Fabric's
/// account-data writes"), performed through the production composition the scene runs: commands recorded through
/// the shown account's `AccountSurface` (the inbox every window action uses), sends through its send path, reactions
/// and removals through the window's `RoomActions`, and a second account through the production sign-in surface and
/// its `SignInModel`, so the corpus's own messages and settings come through the same paths a person's would.
///
/// The corpus actor calls these from its own executor; each action hops to the main actor, where the app lives.
final class SceneFabric: CorpusFabric {
    /// The scene.
    private let scene: DesignScene
    /// Fabric's device.
    let deviceIdentifier: String

    /// The actions of `scene`'s shown account, whose device is `device`.
    init(scene: DesignScene, device: DeviceId) {
        self.scene = scene
        deviceIdentifier = device.rawValue
    }

    /// Joins through `sync.membership` and waits until the store records the join.
    func join(_ room: RoomId, via server: ServerName) async throws(CorpusFailure) {
        try await perform("join \(room.rawValue)") { session in
            _ = try await session.surface.commands.submit(try Command(MembershipCommand(room: room, action: .join(via: [server])), lane: .serial(.room(room)), origin: .ui))
            let facts = RoomFacts(account: session.surface.account.userId)
            try await self.scene.waitForStore("Fabric's join of \(room.rawValue)") { snapshot throws(StoreFailure) in
                if case .known(.joined) = try facts.ownMembership(of: room, in: snapshot) { true } else { false }
            }
        }
    }

    /// Sends through the send path, with the relation the content states as its target and thread.
    func send(type: String, content: JSONObject, in room: RoomId) async throws(CorpusFailure) {
        try await perform("send \(type) into \(room.rawValue)") { session in
            let relation = content["m.relates_to"].flatMap { value -> JSONObject? in if case .object(let object) = value { object } else { nil } }
            let related = relation?["event_id"].flatMap { value -> EventId? in if case .string(let text) = value { try? EventId(text) } else { nil } }
            let relationType = relation?["rel_type"].flatMap { value -> String? in if case .string(let text) = value { text } else { nil } }
            let kind: OutgoingKind =
                switch (type, relationType) {
                case ("m.reaction", _): .reaction
                case (_, "m.replace"): .edit
                case ("m.poll.start", _), ("m.poll.response", _), ("m.poll.end", _): .poll
                case ("m.sticker", _): .sticker
                default: .message
                }
            let thread: SendThread = relationType == "m.thread" ? related.map { .thread(root: $0) } ?? .main : .main
            let send = SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try EventType(type), content: content, kind: kind,
                target: related.map { .event($0) } ?? .none, thread: thread)
            _ = try await session.surface.sends.submit(send, origin: .ui)
        }
    }

    /// Reacts through the window's room actions.
    func react(to event: EventId, in room: RoomId, with key: String) async throws(CorpusFailure) {
        try await perform("react to \(event.rawValue)") { session in
            try await session.actions.react(to: event, in: room, with: key)
        }
    }

    /// Removes through the window's room actions.
    func redact(_ event: EventId, in room: RoomId) async throws(CorpusFailure) {
        try await perform("redact \(event.rawValue)") { session in
            try await session.actions.redact(event, in: room, reason: .none)
        }
    }

    /// Tags through `sync.editSharedDocument`.
    func tag(_ room: RoomId, _ tag: String) async throws(CorpusFailure) {
        try await edit(.roomTags(room, .add(TagName(wireValue: tag), nil)), "tag \(room.rawValue) \(tag)")
    }

    /// Lists a direct chat in `m.direct` through `sync.editSharedDocument`.
    func markDirect(_ room: RoomId, with user: UserId) async throws(CorpusFailure) {
        try await edit(.direct(.add(user, room)), "m.direct \(room.rawValue)")
    }

    /// Records an emoji's use in `m.recent_emoji` through `sync.editSharedDocument`.
    func useEmoji(_ emoji: String) async throws(CorpusFailure) {
        let recent: FabricSync.RecentEmoji
        do {
            recent = try FabricSync.RecentEmoji(emoji)
        } catch {
            throw .fabric("emoji \(emoji): \(error)")
        }
        try await edit(.recentEmoji(.used(recent)), "recent emoji \(emoji)")
    }

    /// Enables a room's image pack for every room through `sync.editSharedDocument`.
    func enableImagePack(in room: RoomId, stateKey: String) async throws(CorpusFailure) {
        try await edit(.imagePackRooms(.enable(room, StateKey(stateKey))), "image pack \(room.rawValue)")
    }

    /// Chooses the key-sharing policy that also shares with every device of a person who publishes no cross-signing
    /// identity (`crossSignedOrIdentityless`, EI 1.18) through `e2ee.sharingPolicy` on the account's inbox, the
    /// setting's own command, and waits until the store holds the choice.
    ///
    /// The corpus's people are nio peers, which never cross-sign their devices. Under the account default
    /// (`crossSignedOnly`, owner decision 15) Fabric withholds every room key from them with `m.unverified`, so no peer
    /// could read Fabric's messages. The system suites' provisioned accounts and the runtime scenario's accounts make
    /// the same choice for their nio peers.
    func shareKeysWithPeopleWithoutCrossSigning() async throws(CorpusFailure) {
        try await perform("the key-sharing policy") { session in
            let change = SharingPolicyCommand(.account(.crossSignedOrIdentityless))
            _ = try await session.surface.commands.submit(try Command(change, lane: .independent, origin: .ui))
            try await self.scene.waitForStore("the key-sharing policy for people without cross-signing") { snapshot throws(StoreFailure) in
                try SharingPolicyStore.account(in: snapshot) == .chosen(.crossSignedOrIdentityless)
            }
        }
    }

    /// Signs in the second account through a production sign-in surface over the scene's process, with the account's
    /// password, and waits until the registry holds it.
    func signInSecondAccount(_ account: TestAccount, on server: String) async throws(CorpusFailure) {
        try await scene.signInAnother(account, on: server)
    }

    /// Submits one shared-document edit on its lane.
    private func edit(_ edit: SharedDocumentEdit, _ what: String) async throws(CorpusFailure) {
        try await perform(what) { session in
            let keyed = try KeyedDocumentEdit(edit)
            _ = try await session.surface.commands.submit(try Command(EditSharedDocumentCommand(keyed), lane: keyed.lane, origin: .ui))
        }
    }

    /// Runs `action` on the main actor with the shown account's session, mapping any failure to a corpus failure.
    private func perform(_ what: String, _ action: @escaping @MainActor (AccountSession) async throws -> Void) async throws(CorpusFailure) {
        do {
            guard let session = await scene.shownSession() else {
                throw CorpusFailure.fabric("\(what): no account is shown")
            }
            try await action(session)
        } catch let failure as CorpusFailure {
            throw failure
        } catch {
            throw .fabric("\(what): \(error)")
        }
    }
}

/// Verification through the window's verification sheet (EI 1.24, ES 1.8.11).
extension SceneFabric {
    /// Waits until the account's store holds a published identity of `user`.
    func waitForIdentity(of user: UserId) async throws(CorpusFailure) {
        try await perform("the identity of \(user.rawValue)") { session in
            let reader = TrustReader(device: OwnDevice(user: session.surface.account.userId, device: session.surface.account.deviceId, account: session.surface.account.key))
            try await self.scene.waitForStore("the identity of \(user.rawValue)") { snapshot throws(StoreFailure) in
                try reader.userIdentity(of: user, in: snapshot) != .noIdentity
            }
        }
    }

    /// Waits until the account's store holds `user`'s identity as verified and since changed.
    func waitForChangedIdentity(of user: UserId) async throws(CorpusFailure) {
        try await perform("the changed identity of \(user.rawValue)") { session in
            let reader = TrustReader(device: OwnDevice(user: session.surface.account.userId, device: session.surface.account.deviceId, account: session.surface.account.key))
            try await self.scene.waitForStore("the changed identity of \(user.rawValue)") { snapshot throws(StoreFailure) in
                try reader.userIdentity(of: user, in: snapshot) == .verifiedThenChanged
            }
        }
    }

    /// Accepts the request from the sheet the window shows for its flow.
    func acceptVerification(_ transaction: String) async throws(CorpusFailure) {
        try await perform("accept verification \(transaction)") { session in
            let flow = try FlowID(transaction)
            let sheet = try await self.scene.waitForSheet(of: flow, in: session.verifications) { phase in
                if case .requested = phase { true } else { false }
            }
            sheet.perform(.accept)
        }
    }

    /// Confirms the codes from the sheet once it compares them.
    func confirmVerificationCodes(_ transaction: String) async throws(CorpusFailure) {
        try await perform("confirm the codes of \(transaction)") { session in
            let flow = try FlowID(transaction)
            let sheet = try await self.scene.waitForSheet(of: flow, in: session.verifications) { phase in
                if case .sasComparing = phase { true } else { false }
            }
            sheet.perform(.confirmSas)
        }
    }

    /// Waits until the flow ended verified, then closes its sheet as the user's Done does, so the next flow's sheet
    /// can open.
    func confirmVerification(_ transaction: String) async throws(CorpusFailure) {
        try await perform("the end of verification \(transaction)") { session in
            let flow = try FlowID(transaction)
            try await self.scene.settle("verification \(transaction) to end verified", timeout: .seconds(120)) {
                if case .done(.verified) = session.verifications.flows[flow]?.phase { true } else { false }
            }
            if let sheet = session.verifications.shown, sheet.flowID == flow {
                session.verifications.closed(sheet)
            }
        }
    }
}
