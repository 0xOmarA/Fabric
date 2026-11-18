import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricTestHarness
import FabricUI
import Foundation
import Synchronization

/// One user signed in through the production sign-in sheet against tuwunel, owned by a production `ProcessRuntime`,
/// with the Settings adapters of the account built by the factories `AccountSettings` uses (`ProfileSettings.composed`,
/// `AdminModeration.composed`) over the owner's parts: the account-policy integration tests' starting point.
///
/// The server's administrator is the operator its template registered first (`TuwunelInstance.admin()`, CR-W13-56), so
/// `with(...)` signs in a user it registers, who is no administrator, unless the test asks for the operator. The proxy can answer
/// `GET /capabilities` with a document the test names, set before the runtime starts, so the stored server facts and
/// every policy read see it. Every step waits on an event that is sure to come (the sheet's state, the coordinator's
/// ownership changes, the intents' commits); nothing polls or keeps a deadline (docs/TESTING.md 2).
struct AccountPolicyRun: Sendable {
    /// The scenario: tuwunel, the proxy, the coordinator and the environment.
    let scenario: GuestScenario
    /// The signed-in user.
    let user: TestAccount
    /// The server's administrator when that is not `user`.
    let administrator: TestAccount?
    /// The account.
    let account: AccountKey
    /// The account's runtime in the owner.
    let owner: AccountRuntime

    /// The settings' runner of account operations over the owner.
    var operations: OwnerOperations {
        OwnerOperations(
            owner: access, readers: owner.readers, feed: owner.feed, context: UIAContext(homeserver: scenario.homeserver, user: .user(user.userID.rawValue)),
            opener: UnopenedPages())
    }

    /// The server administration adapter `AccountSettings.moderation` builds.
    var moderation: AdminModeration {
        AdminModeration.composed(
            owner: access, readers: owner.readers, feed: owner.feed, sender: scenario.coordinator, account: account, access: .member, user: user.userID,
            homeserver: scenario.homeserver, opener: UnopenedPages())
    }

    /// The own profile backend `AccountSettings.profile` builds, on the Mac time zone `zone` gives.
    @MainActor
    func profile(zone: @escaping @Sendable () -> TimeZone) -> ProfileSettings {
        ProfileSettings.composed(
            owner: access, readers: owner.readers, feed: owner.feed, sender: scenario.coordinator, account: account, access: .member, user: user.userID,
            homeserver: scenario.homeserver, staging: scenario.paths.account(account).stagingFolder, zone: zone, opener: UnopenedPages())
    }

    /// The password and account-ending backend `AccountSettings.accountSecurity` builds, its authentication asked through
    /// `stages`.
    @MainActor
    func accountSecurity(stages: any UIAResponder) -> AccountSecuritySettings {
        AccountSecuritySettings.composed(
            owner: access, readers: owner.readers, feed: owner.feed, sender: scenario.coordinator, account: account, access: .member, user: user.userID,
            homeserver: scenario.homeserver, registry: scenario.registry, signals: scenario.environment.signals, journal: journal,
            identity: AccountIdentity(owner: access, commands: owner.submitter), stages: StageResponders(answering: stages), opener: UnopenedPages(),
            time: scenario.environment.time,
            open: { _ in })
    }

    /// The email and phone backend `AccountSettings.contacts` builds, its authentication asked through `stages` and its
    /// codes sent only to the homeserver.
    @MainActor
    func contacts(stages: any UIAResponder) -> ContactSettings {
        let homeserver = scenario.homeserver
        return ContactSettings.composed(
            owner: access, readers: owner.readers, feed: owner.feed, sender: scenario.coordinator, account: account, access: .member, user: user.userID,
            homeserver: homeserver, identity: AccountIdentity(owner: access, commands: owner.submitter), stages: StageResponders(answering: stages),
            opener: UnopenedPages(),
            hosts: { ValidationHosts(homeserver: homeserver, identityServer: nil, issuer: nil) }, open: { _ in })
    }

    /// The people directory the window's profile views read.
    var people: ServerPeopleDirectory {
        ServerPeopleDirectory(account: account, user: user.userID, sender: scenario.coordinator)
    }

    /// The owner's access.
    private var access: OwnerAccess {
        OwnerAccess(
            account: account, coordinator: runtimeCoordinator, attention: scenario.environment.attention, time: scenario.environment.time, feed: owner.feed)
    }

    /// The runtime's ownership coordinator.
    let runtimeCoordinator: OwnershipCoordinator
    /// The runtime's logout journal.
    let journal: RegistryJournalRunner

    /// Runs `body` with `signedIn` signed in and `/capabilities` answered with `capabilities` when given.
    static func with(
        capabilities: JSONValue? = nil, signedIn: AccountPolicyUser = .member, _ body: @Sendable (AccountPolicyRun) async throws -> Void
    ) async throws {
        try await GuestScenario.with(InstanceVariant(suite: "accountpolicy")) { scenario in
            let user: TestAccount
            let administrator: TestAccount?
            switch signedIn {
            case .administrator:
                user = try await scenario.instance.admin()
                administrator = nil
            case .member:
                user = try await scenario.instance.registerUser(prefix: "alice")
                administrator = try await scenario.instance.admin()
            }
            if let capabilities {
                let document: JSONValue = ["capabilities": capabilities]
                _ = try await scenario.proxy.addRule(
                    .exactPath("/_matrix/client/v3/capabilities", method: .get),
                    .replace(ReplacementResponse(status: 200, body: .json(document)), forward: .never))
            }
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let result: Result<Void, any Error>
            do {
                let state = await scenario.signInOnTheSheet(user: user.userID.rawValue, password: user.password)
                guard case .signedIn(let account) = state else {
                    throw AccountPolicyRunFailure.notSignedIn(String(describing: state))
                }
                let owner = try await scenario.acquired(account, in: runtime)
                try await body(
                    AccountPolicyRun(
                        scenario: scenario, user: user, administrator: administrator, account: account, owner: owner,
                        runtimeCoordinator: runtime.coordinator, journal: runtime.journal))
                result = .success(())
            } catch {
                result = .failure(error)
            }
            await runtime.quit(.terminating)
            await running.value
            try result.get()
        }
    }

    /// The proxy's log entries `matching`, since the scenario started.
    func requests(_ matching: (ProxyLogEntry) -> Bool) async throws -> [ProxyLogEntry] {
        try await scenario.proxy.log().filter(matching)
    }

    /// The proxy's entries of `method` requests to a profile field `field`.
    func profileRequests(_ method: String, field: String) async throws -> [ProxyLogEntry] {
        try await requests { $0.method == method && $0.path.contains("/profile/") && $0.path.hasSuffix("/" + field) }
    }

    /// `user`'s whole profile as tuwunel stores it, read by `user`.
    func profileDocument(of user: TestAccount) async throws -> JSONValue {
        let path = "/_matrix/client/v3/profile/\(Self.encoded(user.userID.rawValue))"
        let response = try await scenario.instance.request(RawAdminRequest(method: .get, path: path), as: user).requiring(status: 200..<300, path: path)
        return try response.document().root.decode(JSONValue.self)
    }

    /// The text member `key` of `user`'s profile, or none.
    func profileText(_ key: String, of user: TestAccount) async throws -> String? {
        guard case .object(let object) = try await profileDocument(of: user), case .string(let text)? = object[JSONKey(key)] else {
            return nil
        }
        return text
    }

    /// A public room `creator` makes and `member` joins.
    func sharedRoom(creator: TestAccount, member: TestAccount) async throws -> RoomId {
        let created = try await scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["preset": "public_chat", "room_version": "11"]), as: creator
        ).requiring(status: 200..<300, path: "createRoom")
        let room = try RoomId(try created.document().root.decode(String.self, at: "room_id"))
        _ = try await scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(Self.encoded(room.rawValue))/join", body: [:]), as: member
        ).requiring(status: 200..<300, path: "join")
        return room
    }

    /// The content of `subject`'s member event in `room`, read by `reader`.
    func memberContent(of subject: TestAccount, in room: RoomId, readBy reader: TestAccount) async throws -> JSONValue {
        let path = "/_matrix/client/v3/rooms/\(Self.encoded(room.rawValue))/state/m.room.member/\(Self.encoded(subject.userID.rawValue))"
        let response = try await scenario.instance.request(RawAdminRequest(method: .get, path: path), as: reader).requiring(status: 200..<300, path: path)
        return try response.document().root.decode(JSONValue.self)
    }

    /// The bytes at `uri`, downloaded by `reader` through the authenticated media API.
    func download(_ uri: String, as reader: TestAccount) async throws -> Data {
        let media = try MxcUri(uri)
        let path = "/_matrix/client/v1/media/download/\(media.server.rawValue)/\(media.mediaId)"
        return try await scenario.instance.request(RawAdminRequest(method: .get, path: path), as: reader).requiring(status: 200..<300, path: path).body
    }

    /// `text` percent-encoded as one path segment.
    static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }
}

/// The Mac's time zone as a test sets it.
final class MacTimeZone: Sendable {
    /// The zone now.
    private let zone: Mutex<TimeZone>

    /// The Mac in `identifier`.
    init(_ identifier: String) throws {
        guard let zone = TimeZone(identifier: identifier) else {
            throw AccountPolicyRunFailure.unknownZone(identifier)
        }
        self.zone = Mutex(zone)
    }

    /// The zone now.
    var current: TimeZone {
        zone.withLock { $0 }
    }

    /// The Mac moved to `identifier`.
    func move(to identifier: String) throws {
        guard let moved = TimeZone(identifier: identifier) else {
            throw AccountPolicyRunFailure.unknownZone(identifier)
        }
        zone.withLock { $0 = moved }
    }
}

/// The browser of a run's operations: tuwunel asks these operations for no browser step, so nothing opens a page.
struct UnopenedPages: BrowserPageOpener {
    /// Opens nothing.
    func open(_ url: URL) async {}
}

/// Who a run signs in.
enum AccountPolicyUser: Sendable {
    /// The server's administrator, its operator.
    case administrator
    /// A user the test registers, who is no administrator; the run's `administrator` is the operator.
    case member
}

/// Why a run could not start.
enum AccountPolicyRunFailure: Error {
    /// The sheet did not end signed in.
    case notSignedIn(String)
    /// The time zone name is not one.
    case unknownZone(String)
}
