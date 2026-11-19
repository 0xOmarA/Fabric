import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Synchronization
import Testing

/// Room Settings' Permissions, addresses, directory listing, server ACL and policy server through the production
/// composition (W12.2, W14.10; R041, R053, R056, R059, owner decision 2): each change is refused before queueing where
/// the room's rules or the server forbid it, and recorded as its command otherwise. A test reads the commands it
/// recorded once the store holds the intent its last queued change named (`payloads(of:importedThrough:in:)`), so a
/// change a regression refuses fails it at once instead of leaving it waiting for a command that never comes.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomSettingsAdminCompositionTests {
    /// Carol, a member of the scene's crowded rooms.
    static let carol = try! UserId("@carol:fabric.test")
    /// Power levels in which the account is an admin.
    static let ownPower = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100}}"#)
    /// The room's address.
    static let alias = try! RoomAlias("#plans:fabric.test")

    /// The payloads of the account's intents of `kind`, in creation order, read once the store holds the intent of the
    /// last of `outcomes` (in the order they were made) that queued anything, now or after the commit that imports it.
    /// Each call returns once its commands are in the inbox, which the owner imports in the order they were recorded, so
    /// every command recorded before that intent is in the store too: the store is read once then, and a command that
    /// was never recorded fails the test at once instead of being waited for.
    static func payloads<Kind: IntentKind>(of kind: Kind.Type, importedThrough outcomes: [AdminEditOutcome], in open: OpenWindow) async throws
        -> [Kind.Payload] where Kind.Payload: Sendable
    {
        let queued = outcomes.compactMap { outcome -> IntentID? in
            guard case .queued(let change) = outcome else {
                return nil
            }
            return change.intent
        }
        if let last = queued.last {
            try await RoomSettingsFollowCompositionTests.untilImported(last, in: open)
        }
        return try await open.recordedPayloads(of: kind)
    }

    /// The account's shared-document edits, read as `payloads(of:importedThrough:in:)` reads them.
    static func edits(importedThrough outcomes: [AdminEditOutcome], in open: OpenWindow) async throws -> [SharedDocumentEdit] {
        try await payloads(of: SharedDocumentEditKind<UserDocuments>.self, importedThrough: outcomes, in: open).map(\.edit.edit)
    }

    /// Promoting Carol to moderator queues the one power-level edit; giving her more than the account's own level is
    /// refused with nothing queued. The store is read once the promotion's intent is in it, so a promotion that a
    /// regression refuses fails the test at once.
    @Test func promoteMemberToModeratorQueuesThePowerLevelEditAndAGrantAboveOwnIsRefused() async throws {
        // Arrange
        let moderator = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":50}}"#)
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0], state: [0: [moderator]])
        let settings = open.session.surface.admin.roomSettings
        let room = open.rooms[0]

        // Act
        let above = await settings.setLevel(.user(Self.carol), to: try PowerLevel(51), in: room)
        let promoted = await settings.setLevel(.user(Self.carol), to: try PowerLevel(50), in: room)
        let edits = try await Self.edits(importedThrough: [above, promoted], in: open)
        await open.close()

        // Assert
        #expect(above == .refused(.permissions(.aboveGrantCeiling(50))))
        guard case .queued = promoted else {
            Issue.record("the promotion was \(promoted)")
            return
        }
        #expect(edits == [.powerLevels(room, .setUser(Self.carol, try PowerLevel(50)), .none)])
    }

    /// Publishing and removing an address queue `publishAlias` and `removeAlias` (`PUT` and `DELETE
    /// /directory/room/{alias}`) through the production composition, and removing the room's main address first queues
    /// the edit that clears it from `m.room.canonical_alias`, recorded before the removal.
    ///
    /// Each call returns once its commands are in the inbox, which the owner imports in the order they were recorded, so
    /// once the removal's intent is in the store every command recorded before it is too: the store is read once then,
    /// and a command that was never recorded fails at once instead of being waited for.
    @Test func publishAndRemoveAliasQueueTheDirectoryRequestsAndClearTheMainAddress() async throws {
        // Arrange
        let canonical = SceneState(type: "m.room.canonical_alias", content: ##"{"alias":"#plans:fabric.test"}"##)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.ownPower, canonical]])
        let settings = open.session.surface.admin.roomSettings
        let room = open.rooms[0]

        // Act
        let published = await settings.publish(Self.alias, in: room)
        let removed = await settings.removeAlias(Self.alias, from: room)
        let recorded = try await Self.addressWork(importedThrough: removed, in: open)
        await open.close()

        // Assert
        guard case .queued = published, case .queued = removed else {
            Issue.record("publishing was \(published), removing \(removed)")
            return
        }
        #expect(
            recorded == [
                .admin(.publishAlias(Self.alias, room: room)), .edit(.canonicalAlias(room, .clearMain)), .admin(.removeAlias(Self.alias, room: room)),
            ])
    }

    /// A taken address is said as taken (second audit S9): the server refuses the directory `PUT` with `M_ROOM_IN_USE`,
    /// and adding the alternative answers with that refusal, which the window words "That address is already taken.",
    /// never "Fabric could not save this on your Mac".
    @Test func aTakenAddressIsSaidAsTaken() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.ownPower]])
        open.scene.transport.answer(
            .put, "/_matrix/client/v3/directory/room/#plans:fabric.test", status: 409, body: #"{"errcode":"M_ROOM_IN_USE","error":"Room alias already taken"}"#)
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/directory/room/#plans:fabric.test", status: 200,
            body: #"{"room_id":"!other:fabric.test","servers":["fabric.test"]}"#)
        let admin = open.session.surface.admin.roomSettings
        let room = open.rooms[0]

        // Act
        let outcome = await open.scene.settled { await MainWindowController.publishThenSet(Self.alias, main: false, known: false, in: room, admin: admin) }
        await open.close()

        // Assert
        #expect(outcome == .failed(.connection(.refused(.roomInUse))))
        #expect(RoomAdminCopy.failure(.connection(.refused(.roomInUse))) == "That address is already taken.")
    }

    /// Removing the main address records nothing when its clearing cannot be recorded (the inbox refuses the
    /// shared-document edit as a full disk would): the removal is recorded only once the clearing is, so the room is
    /// never left naming an address that Fabric removed without the clearing it owed.
    @Test func mainAddressRemovalRecordsNothingWhenItsClearingCannotBeRecorded() async throws {
        // Arrange
        let canonical = SceneState(type: "m.room.canonical_alias", content: ##"{"alias":"#plans:fabric.test"}"##)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.ownPower, canonical]])
        let settings = open.session.surface.admin.roomSettings
        let commands = EditsRefused(base: settings.commands)
        let refusing = RoomSettingsAdmin(
            user: settings.user, commands: commands, readers: settings.readers, follower: settings.follower, directory: settings.directory,
            sender: settings.sender)

        // Act
        let removed = await refusing.removeAlias(Self.alias, from: open.rooms[0])
        let passed = commands.passed
        await open.close()

        // Assert
        #expect(removed == .failed(.storage))
        #expect(passed.isEmpty)
    }

    /// Removing an address while the room's addresses cannot be read (the store does not hold the room's state yet, so
    /// whether the alias is its main address is not known) records nothing and answers that the store could not be
    /// read: recording the removal alone could leave the room naming an address Fabric removed without its clearing.
    @Test func aliasRemovalRecordsNothingWhileTheRoomsAddressesCannotBeRead() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.ownPower]])
        let settings = open.session.surface.admin.roomSettings
        let recorder = RecordingSubmitter(settings.commands)
        let recording = RoomSettingsAdmin(
            user: settings.user, commands: recorder, readers: settings.readers, follower: settings.follower, directory: settings.directory,
            sender: settings.sender)
        let unseen = try RoomId("!unseen:fabric.test")
        let reading = await settings.addresses(of: unseen)

        // Act
        let removed = await recording.removeAlias(Self.alias, from: unseen)
        let recorded = recorder.commands
        await open.close()

        // Assert
        guard case .read(.unknown) = reading else {
            Issue.record("the unseen room's addresses read as \(reading)")
            return
        }
        #expect(removed == .failed(.storage))
        #expect(recorded.isEmpty)
    }

    /// The account's room-admin commands and shared-document edits in the order the owner imported them, read once the
    /// store holds the intent `outcome` queued, or shows that the owner imported its command without one, so a command
    /// whose import recorded nothing is missing from the list instead of being waited for
    /// (`RoomSettingsFollowCompositionTests.importStanding(of:readers:inbox:)`), now, after the commit that imports it or
    /// at rest (`AppScene.committed(feed:_:)`); none when it queued nothing, or when the scene came to rest with the
    /// command still in the inbox, where the wait recorded its issue.
    static func addressWork(importedThrough outcome: AdminEditOutcome, in open: OpenWindow) async throws -> [AddressWork] {
        guard case .queued(let change) = outcome else {
            return []
        }
        let last = change.intent
        let readers = try open.scene.readers(of: open.account.key)
        let inbox = try await RoomSettingsFollowCompositionTests.inbox(of: open)
        let imported = await open.scene.committed(feed: open.session.surface.feed) { () async -> Bool? in
            await RoomSettingsFollowCompositionTests.importStanding(of: last, readers: readers, inbox: inbox)
        }
        guard imported != nil else {
            return []
        }
        return try await readers.read { snapshot throws(StoreFailure) -> [AddressWork] in
            var work: [AddressWork] = []
            let kinds = Parameters(RoomAdminKind.id.rawValue, SharedDocumentEditKind<UserDocuments>.id.rawValue)
            for bytes in try snapshot.query(IntentIDsOfTwoKinds.byKinds, kinds) {
                guard let intent = try? IntentID(bytes: bytes) else {
                    continue
                }
                if case .found(let admin) = try IntentRecords.payload(of: intent, as: RoomAdminKind.self, in: snapshot) {
                    work.append(.admin(admin.command.action))
                } else if case .found(let edit) = try IntentRecords.payload(of: intent, as: SharedDocumentEditKind<UserDocuments>.self, in: snapshot) {
                    work.append(.edit(edit.edit.edit))
                }
            }
            return work
        }.value
    }

    /// Making an address that points at another room the main address is refused before queueing, an address that
    /// points here is queued, and the directory listing is read and set through the server's directory endpoints.
    @Test func aliasNotPointingAtTheRoomIsRefusedAndTheDirectoryListingIsSet() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.ownPower]])
        let transport = open.scene.transport
        transport.answer(.get, "/_matrix/client/v3/directory/room/#elsewhere:fabric.test", status: 200, body: #"{"room_id":"!other:fabric.test","servers":["fabric.test"]}"#)
        transport.answer(.get, "/_matrix/client/v3/directory/room/#plans:fabric.test", status: 200, body: #"{"room_id":"!room0:fabric.test","servers":["fabric.test"]}"#)
        transport.answer(.get, "/_matrix/client/v3/directory/list/room/!room0:fabric.test", status: 200, body: #"{"visibility":"private"}"#)
        let settings = open.session.surface.admin.roomSettings
        let room = open.rooms[0]

        // Act
        let elsewhere = await settings.editAddresses(.setMain(try RoomAlias("#elsewhere:fabric.test")), in: room)
        let here = await settings.editAddresses(.setMain(Self.alias), in: room)
        let visibility = await settings.directoryVisibility(of: room)
        let listed = await settings.setDirectoryVisibility(.listed, of: room)
        let edits = try await Self.edits(importedThrough: [elsewhere, here, listed], in: open)
        let admins = try await open.recordedPayloads(of: RoomAdminKind.self).map(\.command.action)
        await open.close()

        // Assert
        #expect(elsewhere == .refused(.addresses(.notThisRoom(try RoomAlias("#elsewhere:fabric.test")))))
        #expect(edits == [.canonicalAlias(room, .setMain(Self.alias))])
        #expect(visibility == .success(.unlisted))
        guard case .queued = listed, case .queued = here else {
            Issue.record("the listing was \(listed), the address \(here)")
            return
        }
        #expect(admins == [.setDirectoryVisibility(room, .listed)])
    }

    /// Blocking a server queues the guarded ACL edit; blocking the account's own server is refused with nothing queued,
    /// and a member below the ACL's level is refused.
    @Test func blockServerQueuesTheGuardedEditAndOwnServerIsNeverBlocked() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, state: [0: [Self.ownPower]])
        let settings = open.session.surface.admin.roomSettings
        let evil = try ACLPattern("evil.example")

        // Act
        let own = await settings.editServerACL(.add(.deny, try ACLPattern("fabric.test")), in: open.rooms[0])
        let member = await settings.editServerACL(.add(.deny, evil), in: open.rooms[1])
        let blocked = await settings.editServerACL(.add(.deny, evil), in: open.rooms[0])
        let edits = try await Self.edits(importedThrough: [own, member, blocked], in: open)
        await open.close()

        // Assert
        #expect(own == .refused(.serverACL(.wouldShutOutOwnServer(try ServerName("fabric.test")))))
        guard case .refused(.serverACL(.denied)) = member, case .queued = blocked else {
            Issue.record("the member's edit was \(member), the admin's \(blocked)")
            return
        }
        #expect(edits == [.serverACL(open.rooms[0], .add(.deny, evil), ServerACLGuard(keeping: try ServerName("fabric.test")))])
    }

    /// The policy server row is absent before v1.18, read-only for a member and changeable for an admin; naming a server
    /// none of whose users has joined is refused, and Remove writes `m.room.policy` with empty content at once.
    @Test func policyServerFollowsTheServerVersionAndPowerAndRemovesAtOnce() async throws {
        // Arrange
        let facts = try MediaEndpointCompositionTests.facts(versions: ["v1.18"])
        let open = try await OpenWindow.launch(rooms: 2, state: [0: [Self.ownPower]]) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        let settings = open.session.surface.admin.roomSettings
        let older = AccountCapabilities(access: .member, versions: .known(SupportedVersions(versions: ["v1.17"])))
        let current = AccountCapabilities(access: .member, versions: facts.versions)
        let offer = PolicyServerOffer(server: try ServerName("policy.example"), ed25519Key: "KEY")

        // Act
        let unsupported = await settings.policyServer(of: open.rooms[0], capabilities: older)
        let admin = await settings.policyServer(of: open.rooms[0], capabilities: current)
        let member = await settings.policyServer(of: open.rooms[1], capabilities: current)
        let absentServer = await settings.setPolicyServer(offer, in: open.rooms[0])
        let removed = await settings.removePolicyServer(in: open.rooms[0])
        let commands = try await Self.payloads(of: SetStateKind.self, importedThrough: [absentServer, removed], in: open).map(\.command)
        await open.close()

        // Assert
        #expect(unsupported == .notSupported)
        #expect(admin == .supported(PolicyServerState(current: .none, change: .changeable)))
        #expect(member == .supported(PolicyServerState(current: .none, change: .readOnly)))
        #expect(absentServer == .refused(.policyServerHasNoMember(try ServerName("policy.example"))))
        guard case .queued = removed else {
            Issue.record("the removal was \(removed)")
            return
        }
        #expect(commands.map(\.eventType.rawValue) == ["m.room.policy"])
        #expect(commands.map(\.content) == [JSONObject()])
    }

    /// Naming a policy server one of whose users has joined the room queues `m.room.policy` on the room's lane with the
    /// server as `via` and the key it published as `public_keys.ed25519` (`m.room.policy.yaml`, owner decision 2).
    @Test func setPolicyServerWithAJoinedUserQueuesThePolicyEventWithItsViaAndKey() async throws {
        // Arrange
        let guarded = try RoomId("!guarded:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.join(
                [SceneRoom(room: guarded, name: "Guarded", others: [try UserId("@bot:policy.example")], state: [Self.ownPower])], in: account.key)
        }
        let offer = PolicyServerOffer(server: try ServerName("policy.example"), ed25519Key: "KEY")

        // Act
        let set = await open.session.surface.admin.roomSettings.setPolicyServer(offer, in: guarded)
        guard case .queued = set else {
            Issue.record("naming the policy server was \(set)")
            await open.close()
            return
        }
        let commands = try await Self.payloads(of: SetStateKind.self, importedThrough: [set], in: open).map(\.command)
        await open.close()

        // Assert
        #expect(commands.map(\.room) == [guarded])
        #expect(commands.map(\.eventType.rawValue) == ["m.room.policy"])
        #expect(commands.map(\.stateKey.rawValue) == [""])
        #expect(commands.map(\.content) == [["via": "policy.example", "public_keys": ["ed25519": "KEY"]]])
    }

    /// A member below the `m.room.canonical_alias` level is refused a main address before anything is resolved or
    /// queued, though the address points at the room.
    @Test func mainAddressBelowTheCanonicalAliasLevelIsRefusedBeforeQueueing() async throws {
        // Arrange
        let member = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100}}"#)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [member]])
        open.scene.transport.answer(.get, "/_matrix/client/v3/directory/room/#plans:fabric.test", status: 200, body: #"{"room_id":"!room0:fabric.test","servers":["fabric.test"]}"#)
        let settings = open.session.surface.admin.roomSettings

        // Act
        let outcome = await settings.editAddresses(.setMain(Self.alias), in: open.rooms[0])
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        guard case .refused(.addresses(.denied(.belowLevel(let required)))) = outcome else {
            Issue.record("the member's address edit was \(outcome)")
            return
        }
        #expect(required.level == 50)
        #expect(!kinds.contains(SharedDocumentEditKind<UserDocuments>.id.rawValue))
    }
}

extension OpenWindow {
    /// Returns once the owner imported every command recorded so far: a probe recorded now through the window's own
    /// submitter (a directory listing of the first room, which nobody answers) is imported after them, as the owner
    /// imports commands in the order they were recorded, and its import always comes, since it is in the inbox once
    /// `submit` returns. A test of a backend whose outcome names no intent reads the store once after this.
    func untilEveryRecordedCommandIsImported() async throws {
        try #require(try await everyRecordedCommandImported() == true)
    }

    /// How the probe of `untilEveryRecordedCommandIsImported()` was imported, read now, after each commit of the
    /// window's feed and at rest (`AppScene.committed(feed:_:)`): `true` with its row stored, `false` without one
    /// (`importStanding(of:readers:inbox:)`); `nil` when the scene came to rest with the probe still in the inbox, where
    /// the wait recorded its issue, or when the waiting task was cancelled first, where it recorded none.
    func everyRecordedCommandImported(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Bool? {
        let probe = try Command(RoomAdminCommand(.setDirectoryVisibility(rooms[0], .listed)), lane: .independent, origin: .ui)
        let readers = try scene.readers(of: account.key)
        let inbox = try await RoomSettingsFollowCompositionTests.inbox(of: self)
        let intent = IntentID(try await session.surface.commands.submit(probe).id)
        return await scene.committed(feed: session.surface.feed, sourceLocation: sourceLocation) { () async -> Bool? in
            await RoomSettingsFollowCompositionTests.importStanding(of: intent, readers: readers, inbox: inbox)
        }
    }

    /// What `read` finds once `found` takes it, read now and after each commit of the window's feed; or, once `ended`
    /// returned (the work that records the commands ended: the window's commands, a form's model) and every command
    /// recorded by then was imported (`everyRecordedCommandImported()`), what `read` finds then, whatever it is. So work
    /// that refused, or a command imported without a row, ends the wait with that read for the test's expectations
    /// instead of leaving it waiting for a row that cannot come, and work that never ends (it follows a request nobody
    /// answers) leaves the commits to end it. The read at the commits is a plain `CommitWait.until(feed:_:)`, raced
    /// against that end, which runs through the scene: `ended` settles it, and the probe's import is read through
    /// `AppScene.committed(feed:_:)`, so when neither comes the scene's rest ends the race failed.
    func recorded<Value: Sendable>(
        _ read: @escaping @Sendable () async throws -> Value, until found: @escaping @Sendable (Value) -> Bool,
        orOnceEnded ended: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> Value {
        let feed = session.surface.feed
        let open = self
        let answer = await withTaskGroup(of: RecordedRead<Value>.self) { group -> RecordedRead<Value> in
            group.addTask {
                let value = await CommitWait.until(feed: feed) { () async -> Value? in
                    guard let value = try? await read(), found(value) else {
                        return nil
                    }
                    return value
                }
                return value.map(RecordedRead.read) ?? .cancelled
            }
            group.addTask {
                await ended()
                guard !Task.isCancelled else {
                    return .cancelled
                }
                guard (try? await open.everyRecordedCommandImported()) != nil else {
                    return Task.isCancelled ? .cancelled : .unread
                }
                return (try? await read()).map(RecordedRead.read) ?? .unread
            }
            for await answer in group where !answer.isCancelled {
                group.cancelAll()
                return answer
            }
            return .unread
        }
        guard case .read(let value) = answer else {
            Issue.record("the store could not be read once the recording work ended")
            throw RecordedReadFailure.unread
        }
        return value
    }

    /// The kinds of the account's intents in creation order once they hold `kind`, or as the store holds them once
    /// `ended` returned and every command recorded by then was imported (`recorded(_:until:orOnceEnded:)`).
    func intentKinds(holding kind: String, orOnceEnded ended: @escaping @MainActor @Sendable () async -> Void) async throws -> [String] {
        let scene = scene
        let key = account.key
        return try await recorded({ try await scene.intentKinds(of: key) }, until: { $0.contains(kind) }, orOnceEnded: ended)
    }
}

/// How one side of `OpenWindow.recorded(_:until:orOnceEnded:)` ended.
private enum RecordedRead<Value: Sendable>: Sendable {
    /// It read this.
    case read(Value)
    /// The work ended, but the probe could not be recorded or the store read.
    case unread
    /// It was cancelled, or its feed ended, before it read anything.
    case cancelled

    /// Whether it was cancelled: the other side decides.
    var isCancelled: Bool {
        if case .cancelled = self {
            return true
        }
        return false
    }
}

/// Why `OpenWindow.recorded(_:until:orOnceEnded:)` returned nothing.
enum RecordedReadFailure: Error {
    /// The store could not be read once the recording work ended.
    case unread
}

/// One recorded command of an address change: a room-admin request or a shared-document edit.
enum AddressWork: Sendable, Equatable {
    /// A `sync.roomAdmin` command.
    case admin(RoomAdminAction)
    /// A `sync.editSharedDocument` command.
    case edit(SharedDocumentEdit)
}

/// The IDs of the intents of two kinds, in the order the owner imported them (one import page is one commit, whose
/// rows are inserted in the inbox's order).
enum IntentIDsOfTwoKinds: StoreQuery {
    /// By kinds.
    case byKinds

    /// The two kinds.
    typealias Bindings = Parameters<String, String>
    /// The intent ID.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind IN (?, ?) ORDER BY created_commit, rowid" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}

/// Records commands through the window's own submitter, except shared-document edits, which it refuses as a full disk
/// would, and lists the kinds of the commands it passed on.
private final class EditsRefused: CommandSubmitter {
    /// The window's submitter.
    private let base: any CommandSubmitter
    /// The kinds passed on, in order.
    private let kinds = Mutex<[CommandKindID]>([])

    /// A submitter in front of `base`.
    init(base: any CommandSubmitter) {
        self.base = base
    }

    /// The kinds of the commands passed on so far, in order.
    var passed: [CommandKindID] {
        kinds.withLock { $0 }
    }

    /// Refuses a shared-document edit; passes any other command on.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        guard command.kind != EditSharedDocumentCommand.kind else {
            throw .diskFull
        }
        kinds.withLock { $0.append(command.kind) }
        return try await base.submit(command)
    }
}
