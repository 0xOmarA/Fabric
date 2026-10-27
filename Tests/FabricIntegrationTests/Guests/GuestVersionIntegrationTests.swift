import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A guest's list follows the version its server advertises (ES 1.2.7, 1.4.7; EI S13): the entries the module added
/// later, and redaction through `PUT /send`, are offered only on a server that advertises their version.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(10)))
struct GuestVersionIntegrationTests {
    /// The proxy rewrites `/versions` and `guest_strict` follows the rewritten answer; after each rewrite the guest is
    /// relaunched, so its owner records the facts at acquisition, and the capabilities are read from the facts its store
    /// recorded (what every view model reads, ES 1.4.7). On v1.15 removing the display name and redaction need a full
    /// account, and neither request is sent while setting the name works; on v1.17 the removal is offered and its
    /// production command removes the name from tuwunel's profile, and redaction still is not offered; on v1.19 both
    /// are offered and work: the removal again, and the guest's own message redacted through `PUT /send` with
    /// `m.room.redaction` (never `/redact`), which tuwunel applies. Before those steps, on a server advertising up to
    /// v1.11 (tuwunel serving the legacy media reads), the guest's stored facts give its `MediaLocator` the legacy
    /// generation, and a history bundle the EI bundle driver (nio, whose devices the guest learned by sending an encrypted
    /// message into a room they share, which holds when the server lazy-loads members)
    /// shares when it invites the guest to an encrypted room is downloaded through the legacy read with no token, its
    /// sessions imported so nio's messages from before the invite decrypt; on v1.12 the next bundle is downloaded through the authenticated read with the guest's token and
    /// imported as well. `guest_strict` refuses nothing in the whole run.
    @Test func guestListFollowsTheAdvertisedVersion() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", media: .legacyReadsAllowed, guests: .allowed)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let nio = try await NioPeer.start(
                account: member, homeserver: scenario.instance.baseURL,
                extensions: [HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)])
            let first = try await GuestRun.start(scenario)
            let room = try await GuestRooms.joinOne(first, member: member)
            try await nio.syncOnce()
            let shared = try await GuestGates.encryptedRoom(as: member, in: scenario)
            try await GuestRooms.join(shared, run: first)
            try await GuestVersions.learnDevices(of: member.userID, sharing: shared, run: first)
            let start = try await scenario.proxy.logMark()

            // Act
            let legacy = try await GuestVersions.advertise(["v1.1", "v1.2", "v1.11"], relaunching: first)
            let legacyGeneration = try await GuestVersions.mediaGeneration(of: legacy.run)
            let legacyMark = try await scenario.proxy.logMark()
            let legacyBundle = try await GuestVersions.shareBundle(by: nio, as: member, with: legacy.run)
            let legacyReads = try await GuestVersions.downloads(since: legacyMark, in: scenario)
            let authenticated = try await GuestVersions.advertise(["v1.1", "v1.2", "v1.12"], relaunching: legacy.run)
            let authenticatedGeneration = try await GuestVersions.mediaGeneration(of: authenticated.run)
            let authenticatedMark = try await scenario.proxy.logMark()
            let authenticatedBundle = try await GuestVersions.shareBundle(by: nio, as: member, with: authenticated.run)
            let authenticatedReads = try await GuestVersions.downloads(since: authenticatedMark, in: scenario)
            await nio.stop()
            let old = try await GuestVersions.advertise(["v1.1", "v1.2", "v1.15"], relaunching: authenticated.run)
            try await GuestVersions.setName("Ada", run: old.run)
            let oldName = try await GuestVersions.displayName(of: old.run, as: member)
            let middleMark = try await scenario.proxy.logMark()
            let middle = try await GuestVersions.advertise(["v1.1", "v1.2", "v1.17"], relaunching: old.run)
            try await GuestVersions.removeName(run: middle.run)
            let middleName = try await GuestVersions.displayName(of: middle.run, as: member)
            let newMark = try await scenario.proxy.logMark()
            let new = try await GuestVersions.advertise(["v1.1", "v1.2", "v1.19"], relaunching: middle.run)
            try await GuestVersions.setName("Ada again", run: new.run)
            try await GuestVersions.removeName(run: new.run)
            let newName = try await GuestVersions.displayName(of: new.run, as: member)
            let message = try await GuestVersions.sendOwnMessage("redact me", in: room, run: new.run, as: member)
            try await GuestPositions.submit(
                RedactCommand(room: room, target: .event(message), reason: .none, transaction: .generate()), lane: room, run: new.run)
            let redacted = try await GuestVersions.waitUntilRedacted(message, in: room, as: member, scenario: scenario)
            let log = try await scenario.proxy.log(since: start).filter { $0.accessToken == new.run.tokenText }
            let forbidden = try await scenario.proxy.guestState().forbidden
            await new.run.stop()

            // Assert
            #expect(legacyGeneration == .legacy)
            #expect(legacyBundle == ["before the invite"], "\(legacyReads.map { "\($0.method) \($0.path) \(String(describing: $0.status))" })")
            #expect(legacyReads.map { "\($0.path.hasPrefix("/_matrix/media/v3/download/")) \($0.accessToken == nil) \($0.status ?? 0)" } == ["true true 200"])
            #expect(authenticatedGeneration == .authenticated)
            #expect(authenticatedBundle == ["before the invite"], "\(authenticatedReads.map { "\($0.method) \($0.path) \(String(describing: $0.status))" })")
            #expect(
                authenticatedReads.map { "\($0.path.hasPrefix("/_matrix/client/v1/media/download/")) \($0.accessToken == authenticated.run.tokenText) \($0.status ?? 0)" }
                    == ["true true 200"])
            #expect(old.capabilities.availability(of: .removeDisplayName) == .needsFullAccount)
            #expect(old.capabilities.availability(of: .redact) == .needsFullAccount)
            #expect(old.capabilities.availability(of: .setDisplayName) == .offered)
            #expect(oldName == "Ada")
            #expect(middle.capabilities.availability(of: .removeDisplayName) == .offered)
            #expect(middle.capabilities.availability(of: .redact) == .needsFullAccount)
            #expect(middleName == nil)
            #expect(new.capabilities.availability(of: .removeDisplayName) == .offered)
            #expect(new.capabilities.availability(of: .redact) == .offered)
            #expect(newName == nil)
            #expect(redacted)
            #expect(log.filter { $0.index < middleMark && GuestVersions.isNameRemoval($0) }.isEmpty)
            #expect(log.filter { $0.index >= middleMark && $0.index < newMark && GuestVersions.isNameRemoval($0) }.map(\.status) == [200])
            #expect(log.filter { $0.index < newMark && GuestVersions.isRedaction($0) }.isEmpty)
            #expect(log.filter { $0.index >= newMark && GuestVersions.isRedaction($0) }.map(\.status) == [200])
            #expect(log.filter { $0.path.contains("/redact/") }.isEmpty)
            #expect(forbidden == 0)
        }
    }
}

/// A guest relaunched under rewritten versions and the capabilities its stored facts give.
struct VersionStep: Sendable {
    /// The relaunched guest.
    let run: GuestRun
    /// Its capabilities.
    let capabilities: AccountCapabilities
}

/// The steps of the version scenario.
enum GuestVersions {
    /// Rewrites `/versions` to `versions` (replacing any earlier rewrite), relaunches `run`'s guest and waits until its
    /// store recorded them; the relaunched guest and its capabilities.
    static func advertise(_ versions: [String], relaunching run: GuestRun) async throws -> VersionStep {
        let proxy = run.scenario.proxy
        await run.stop()
        try await proxy.clearRules()
        _ = try await proxy.addRule(
            ProxyMatch(path: "^/_matrix/client/versions$"), .rewrite([.set(path: "versions", value: .array(versions.map { .string($0) }))]))
        let relaunched = try await GuestRun.relaunch(run)
        let readers = try run.scenario.readers(of: run.account)
        let expected = Knowledge<SupportedVersions>.known(SupportedVersions(versions: versions))
        let recorded = try await eventuallyFinds("the guest recorded the rewritten versions", timeout: .seconds(60)) {
            let facts = try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
            return Self.versions(of: facts) == Self.versions(of: expected) ? facts.values.versions : nil
        }
        let row = try await relaunched.current()
        return VersionStep(run: relaunched, capabilities: AccountCapabilities(access: row.access, versions: recorded))
    }

    /// The media endpoints the guest's stored facts give it (its `MediaLocator`'s generation).
    static func mediaGeneration(of run: GuestRun) async throws -> MediaEndpointGeneration {
        let readers = try run.scenario.readers(of: run.account)
        let access = try await run.current().access
        return try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value.mediaEndpointGeneration(for: access)
    }

    /// nio creates an encrypted room that allows guests, sends a message there, invites the guest and shares a history
    /// bundle of its sessions with the guest's device (`ext_ei_bundle_share`); the guest joins through its production
    /// join and opens nio's message from before the invite through its owner's pagination controller, as a link to it
    /// does (`/context`). Returns the bodies of nio's messages the guest's store decrypts.
    static func shareBundle(by nio: NioPeer, as member: TestAccount, with run: GuestRun) async throws -> [String] {
        let scenario = run.scenario
        let room = try await GuestGates.encryptedRoom(as: member, in: scenario)
        try await nio.syncOnce()
        let before = try await nio.sendText("before the invite", to: room)
        try await GuestTombstones.invite(run.row.userId, to: room, as: member, in: scenario)
        _ = try await nio.peer.send(
            "ext_ei_bundle_share",
            ["room": .string(room.rawValue), "user_id": .string(run.row.userId.rawValue), "device_id": .string(run.row.deviceId.rawValue)])
        try await GuestRooms.waitForRooms([room], of: run)
        try await GuestRooms.join(room, run: run)
        let readers = try scenario.readers(of: run.account)
        let owner = try await scenario.owner(of: run.account, in: run.runtime)
        _ = try await eventuallyFinds("the guest's store shows the room joined", timeout: .seconds(60)) {
            try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(JoinedRoomProbe.byRoom, room.rawValue) }.value.first
        }
        _ = await owner.paginationController(sender: scenario.coordinator, time: .system).paginate(.focus(room, before))
        do {
            return [try await GuestSalvage.waitForDecryption(before, readers: readers)]
        } catch {
            let bundles = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(BundleProbe.states, NoBindings()) }.value
            let sessions = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(BundleProbe.sessions, NoBindings()) }.value
            let reasons = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(BundleProbe.undecryptable, NoBindings()) }.value
            return ["not decrypted; bundle states \(bundles), sessions \(sessions), undecryptable \(reasons)"]
        }
    }

    /// Brings `user`'s devices into the guest's store through a path that holds whatever the server sends of the room's
    /// members, then waits until the store lists them, so the sessions of a bundle from `user` can be attributed to their
    /// device when it is imported (EI 1.30, 1.21). Joining `room` alone is not enough: a server that lazy-loads members
    /// (the `lazy-everywhere` profile) leaves `user`'s membership out of the join, so EI 1.14's tracking never names
    /// them, and a partial room's members are fetched only before an encrypt step, a member list or a sender lookup
    /// (DC 9.3). The guest therefore sends an encrypted message into `room` through its production send, whose encrypt
    /// step completes the members and queries their keys.
    static func learnDevices(of user: UserId, sharing room: RoomId, run: GuestRun) async throws {
        try await GuestRooms.waitForRooms([room], of: run)
        try await GuestGates.sendEncrypted("to learn the host's devices", in: room, run: run)
        let readers = try run.scenario.readers(of: run.account)
        _ = try await eventuallyFinds("the guest knows the inviter's devices", timeout: .seconds(60)) {
            let devices = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(DeviceProbe.ofUser, user.rawValue) }.value
            return devices.first
        }
    }

    /// The media downloads logged after `mark`, legacy or authenticated.
    static func downloads(since mark: Int, in scenario: GuestScenario) async throws -> [ProxyLogEntry] {
        try await scenario.proxy.log(since: mark).filter {
            $0.method == "GET" && ($0.path.hasPrefix("/_matrix/media/v3/download/") || $0.path.hasPrefix("/_matrix/client/v1/media/download/"))
        }
    }

    /// The advertised version list of stored facts.
    private static func versions(of facts: StoredServerFacts) -> [String]? {
        versions(of: facts.values.versions)
    }

    /// The advertised version list of known versions.
    private static func versions(of knowledge: Knowledge<SupportedVersions>) -> [String]? {
        guard case .known(let supported) = knowledge else {
            return nil
        }
        return supported.versions
    }

    /// Sets the guest's display name through its production profile edit and waits until tuwunel answered it.
    static func setName(_ name: String, run: GuestRun) async throws {
        let mark = try await run.scenario.proxy.logMark()
        try await submit(ProfileEditOperation.set(field: "displayname", value: .string(name)), run: run)
        try await waitForProfileWrite(method: "PUT", since: mark, run: run)
    }

    /// Removes the guest's display name through its production profile edit and waits until tuwunel answered it.
    static func removeName(run: GuestRun) async throws {
        let mark = try await run.scenario.proxy.logMark()
        try await submit(ProfileEditOperation.remove(field: "displayname"), run: run)
        try await waitForProfileWrite(method: "DELETE", since: mark, run: run)
    }

    /// Submits `operation` on the account-security lane.
    private static func submit(_ operation: ProfileEditOperation, run: GuestRun) async throws {
        let owner = try await run.scenario.owner(of: run.account, in: run.runtime)
        _ = try await owner.submitter.submit(try Command(AccountOperationCommand(operation), lane: .serial(.accountSecurity), origin: .ui))
    }

    /// Waits until a display-name request of `method` with the guest token was answered after `mark`.
    private static func waitForProfileWrite(method: String, since mark: Int, run: GuestRun) async throws {
        let proxy = run.scenario.proxy
        let token = run.tokenText
        _ = try await eventuallyFinds("the display-name \(method) was answered", timeout: .seconds(60)) {
            try await proxy.log(since: mark).first {
                $0.method == method && $0.accessToken == token && $0.path.hasSuffix("/displayname") && $0.progress == .finished
            }
        }
    }

    /// The guest's display name as tuwunel's profile holds it, read by `member`; `nil` when it has none.
    static func displayName(of run: GuestRun, as member: TestAccount) async throws -> String? {
        let response = try await run.scenario.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/profile/\(GuestRooms.encoded(run.row.userId.rawValue))"), as: member)
        guard response.status == 200 else {
            return nil
        }
        return try? response.document().root.decode(String.self, at: "displayname")
    }

    /// Sends `body` as the guest through the production send and returns its event ID as `member` reads it.
    static func sendOwnMessage(_ body: String, in room: RoomId, run: GuestRun, as member: TestAccount) async throws -> EventId {
        try await GuestPositions.submit(try RecentEmojiRuntimeTests.text(body, in: room), lane: room, run: run)
        let instance = run.scenario.instance
        let sender = run.row.userId.rawValue
        return try await eventuallyFinds("the guest's message reached the room", timeout: .seconds(60)) {
            let chunk = try await instance.request(
                RawAdminRequest(
                    method: .get, path: "/_matrix/client/v3/rooms/\(GuestRooms.encoded(room.rawValue))/messages", query: ["dir": "b", "limit": "20"]),
                as: member
            ).requiring(status: 200..<300, path: "messages").document().root.member("chunk").elements()
            for event in chunk where (try? event.decode(String.self, at: "sender")) == sender {
                if (try? event.member("content").decode(String.self, at: "body")) == body {
                    return try EventId(try event.decode(String.self, at: "event_id"))
                }
            }
            return nil
        }
    }

    /// Waits until tuwunel serves `event` redacted to `member`.
    static func waitUntilRedacted(_ event: EventId, in room: RoomId, as member: TestAccount, scenario: GuestScenario) async throws -> Bool {
        let instance = scenario.instance
        return try await eventuallyFinds("tuwunel applied the guest's redaction", timeout: .seconds(60)) {
            let root = try await instance.request(
                RawAdminRequest(
                    method: .get, path: "/_matrix/client/v3/rooms/\(GuestRooms.encoded(room.rawValue))/event/\(GuestRooms.encoded(event.rawValue))"),
                as: member
            ).requiring(status: 200..<300, path: "event").document().root
            return (try? root.member("content").decode(String.self, at: "body")) == nil ? true : nil
        }
    }

    /// Whether a logged request removes the display name.
    static func isNameRemoval(_ entry: ProxyLogEntry) -> Bool {
        entry.method == "DELETE" && entry.path.hasSuffix("/displayname")
    }

    /// Whether a logged request sends a redaction.
    static func isRedaction(_ entry: ProxyLogEntry) -> Bool {
        entry.method == "PUT" && entry.path.contains("/send/m.room.redaction/")
    }
}

/// The guest store's history bundles, inbound sessions and undecryptable events, for the failure message.
private enum BundleProbe: StoreQuery {
    /// Every bundle's state (1 stored, 2 importing, 3 imported, 4 expired).
    case states
    /// Every inbound session's ID and provenance code.
    case sessions
    /// Every undecryptable event's session and reason code.
    case undecryptable

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row as text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .states: "SELECT CAST(state AS TEXT) FROM pending_bundle ORDER BY received_at"
        case .sessions: "SELECT session_id || ' ' || provenance FROM inbound_megolm ORDER BY session_nid"
        case .undecryptable: "SELECT coalesce(session_id, '-') || ' ' || reason FROM undecryptable ORDER BY event_nid"
        }
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A user's devices in the guest's store.
private enum DeviceProbe: StoreQuery {
    /// By user ID.
    case ofUser

    /// The user ID.
    typealias Bindings = String
    /// A device ID.
    typealias Row = String

    /// The SQL: listing 1 is `listed`.
    var sql: StaticString {
        "SELECT d.device_id FROM device AS d JOIN user_ref AS u ON u.user_nid = d.user_nid WHERE u.user_id = ?1 AND d.listing = 1"
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Whether the guest's store holds a room as joined.
private enum JoinedRoomProbe: StoreQuery {
    /// By room ID.
    case byRoom

    /// The room ID.
    typealias Bindings = String
    /// The room ID.
    typealias Row = String

    /// The SQL: own membership 1 is `joined`.
    var sql: StaticString {
        "SELECT r.room_id FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE m.own_membership = 1 AND r.room_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
