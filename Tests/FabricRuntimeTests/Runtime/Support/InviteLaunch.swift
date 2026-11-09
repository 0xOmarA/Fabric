import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestServer
import FabricTestStore
import FabricTestTime
import FabricWork

/// One launch of the production `ProcessRuntime` whose requests go to a `MemoryHomeserver`, for the capability tests
/// of the history share an invite creates (EI 1.30, D7; the A53 repair R197): the invite is submitted through the inbox
/// submitter of the account runtime the runtime's `OwnerAssembly` composed, as the window's `CommandInviter` submits it,
/// imported by that runtime's importer, and run by its intent engine, so a composition whose registry lacks
/// `ShareHistoryKind` or whose handler skips the share is seen.
///
/// The account is joined to `room` (encrypted) with carol, and the room has one outbound session, so a share has a
/// session to bundle. The server answers nothing on its own: every request parks until the test answers it, so the
/// order in which the share's upload and the invite reach the server is the runtime's alone.
struct InviteLaunch: Sendable {
    /// The room the account invites to.
    static let room = try! RoomId("!invite:fabric.test")
    /// The member who created the room.
    static let carol = try! UserId("@carol:fabric.test")
    /// Carol's only device.
    static let carolPhone = try! DeviceId("CAROLPHONE")
    /// The user the account invites.
    static let bob = try! UserId("@bob:fabric.test")
    /// The bundle's upload (`POST /_matrix/media/v3/upload`).
    static let upload = RequestPattern(.post, "/_matrix/media/v3/upload")
    /// The invite of bob to the room; its path is the endpoint's whoever sends it.
    static let invite = RequestPattern(
        .post,
        ServerRequest(
            InviteUser(roomId: room, request: InviteUserRequest(userId: bob, reason: nil)),
            scope: .anonymous(try! HomeserverURL(validating: "https://memory.invalid"))
        ).path)

    /// The homeserver.
    let server: MemoryHomeserver
    /// The process runtime and the account's runtime.
    let launch: PolicyLaunch
    /// The clocks of the runtime, whose activity counts the runtime's tracked tasks and the server's waits.
    let time: TimeSource

    /// Starts a process runtime that owns a signed-in account joined to `room`, whose history visibility is
    /// `visibility`, and creates the room's outbound session.
    static func start(visibility: String) async throws -> InviteLaunch {
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let unit = try await RuntimeUnit.make(time: time.timeSource, sender: server.sender(time: time.timeSource))
        let account = try await unit.signIn()
        let launch = try await PolicyLaunch.start(unit, account: account)
        try await launch.seed(rooms: [room], peer: carol, device: carolPhone, visibility: visibility)
        _ = try await launch.prepare(room)
        return InviteLaunch(server: server, launch: launch, time: time.timeSource)
    }

    /// Submits the invite of bob as the window does (`RoomCommands.command` on the room's serial lane, origin `ui`)
    /// through the account's inbox submitter and runs the runtime's importer over the inbox; the invite's intent.
    func inviteBob() async throws -> IntentID {
        let command = try Command(MembershipCommand(room: Self.room, action: .invite(Self.bob)), lane: .serial(.room(Self.room)), origin: .ui)
        let receipt = try await launch.owner.submitter.submit(command)
        let importer = await launch.owner.owner.importer
        _ = try await importer.importPending()
        return IntentID(receipt.id)
    }

    /// The history shares, the invite's state and its dependencies, as the import left them.
    func imported(_ invite: IntentID) async throws -> ImportedInvite {
        try await launch.owner.readers.read { snapshot throws(StoreFailure) in
            var shares: [IntentID] = []
            for bytes in try snapshot.query(LaunchIntentQuery.ofKind, ShareHistoryKind.id.rawValue) {
                guard let id = try? IntentID(bytes: bytes) else {
                    continue
                }
                shares.append(id)
            }
            let state: IntentState? =
                switch try IntentRecords.header(of: invite, in: snapshot) {
                case .found(let header): header.state
                case .noRow: nil
                }
            return ImportedInvite(
                shares: shares, inviteState: state, dependencies: try snapshot.query(LaunchDependencyQuery.of, invite.bytes))
        }.value
    }

    /// The state of `intent` now; absent once its row is gone.
    func state(of intent: IntentID) async throws(StoreFailure) -> IntentState? {
        try await launch.owner.readers.read { snapshot throws(StoreFailure) -> IntentState? in
            switch try IntentRecords.header(of: intent, in: snapshot) {
            case .found(let header): header.state
            case .noRow: nil
            }
        }.value
    }

    /// Returns once the state of `intent` (absent when its row is gone) satisfies `reached`, re-reading it on every
    /// commit of the account's change feed, so the wait ends with the commit that made the state and never on a
    /// clock (`CommitWait.until(feed:idle:_:)`). When the launch's work goes idle first (no tracked task busy and none
    /// waiting on the outside; every request goes to the memory homeserver, whose waits are tracked) and the state
    /// still falls short, nothing will commit without a new stimulus, so the wait throws `InviteLaunchError.idle`
    /// naming `stage`, the state and the activity's tasks: a stage that never comes fails its test at once instead of
    /// hanging it until the runner's watchdog, whose report names only the waits of FabricTestHarness's journal,
    /// which unit tests do not link (docs/TESTING.md 2 "Waiting").
    func follow(_ intent: IntentID, until stage: String, _ reached: @escaping @Sendable (IntentState?) -> Bool)
        async throws -> IntentState?
    {
        let follower = self
        do throws(CommitWaitFailure<StoreFailure>) {
            return try await CommitWait.until(feed: launch.owner.feed, idle: time.activity) {
                () async throws(StoreFailure) -> FollowedState? in
                let state = try await follower.state(of: intent)
                return reached(state) ? FollowedState(state: state) : nil
            }.state
        } catch .idle {
            throw InviteLaunchError.idle(
                stage: stage, state: try await state(of: intent), activity: String(describing: time.activity.snapshot))
        } catch .read(let failure) {
            throw failure
        } catch {
            throw InviteLaunchError.stoppedWaiting(stage: stage)
        }
    }

    /// Applies the room's state with bob invited, as the stream delivers the invite the server accepted, so the
    /// invite's observation holds.
    func streamDeliversBobsInvite() async throws {
        let me = await launch.owner.context.user
        let delta = try PolicyLaunch.joined(Self.room, members: [me, Self.carol], creator: Self.carol, visibility: "shared", invited: [Self.bob])
        let ingest = RoomStateIngest(account: me)
        try await launch.write { txn throws(StoreFailure) in
            try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// The bundle uploads and invites the server received, in arrival order.
    func uploadsAndInvites() -> [SharedRequest] {
        server.exchanges.compactMap { exchange in
            if Self.upload.matches(exchange.request) {
                return .upload
            }
            return Self.invite.matches(exchange.request) ? .invite : nil
        }
    }

    /// Quits the runtime, then stops the server, so no request stays parked.
    func quit() async {
        await launch.quit()
        server.shutDown()
    }
}

/// A state `InviteLaunch.follow(_:until:_:)` waited for.
private struct FollowedState: Sendable {
    /// The intent's state; absent once its row is gone.
    let state: IntentState?
}

/// Why `InviteLaunch.follow(_:until:_:)` did not reach its stage.
enum InviteLaunchError: Error {
    /// The launch's work went idle at `state` (absent: no row) before `stage` came; `activity` lists its tasks then.
    case idle(stage: String, state: IntentState?, activity: String)
    /// The wait ended (its task cancelled or the feed gone) before `stage` came.
    case stoppedWaiting(stage: String)
}

/// A request of the share or the invite, as the server received it.
enum SharedRequest: Sendable, Equatable {
    /// The bundle's upload.
    case upload
    /// The invite.
    case invite
}

/// What the import of an invite created.
struct ImportedInvite: Sendable {
    /// Every `e2ee.shareHistory` intent, oldest first.
    let shares: [IntentID]
    /// The invite intent's state; absent when the import created none.
    let inviteState: IntentState?
    /// The invite's dependencies.
    let dependencies: [LaunchDependency]
}

/// One dependency row of an intent.
struct LaunchDependency: Sendable, Equatable, SQLRowDecodable {
    /// The intent waited for.
    let target: IntentID
    /// `intent_dependency.kind` (1 mustSucceedFirst, 2 mustAttemptFirst).
    let kind: Int64

    /// A dependency from its parts.
    init(target: IntentID, kind: Int64) {
        self.target = target
        self.kind = kind
    }

    /// Decodes `depends_on, kind`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let target = try? IntentID(bytes: try row.blob(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.target = target
        kind = try row.int64(1)
    }
}

/// The intents of one kind, oldest first.
private enum LaunchIntentQuery: StoreQuery {
    /// By kind.
    case ofKind

    /// The kind.
    typealias Bindings = String
    /// The intent ID's bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = ? ORDER BY created_commit, intent_id" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// The dependencies of one intent.
private enum LaunchDependencyQuery: StoreQuery {
    /// By dependent.
    case of

    /// The dependent's ID bytes.
    typealias Bindings = [UInt8]
    /// One dependency.
    typealias Row = LaunchDependency

    /// The SQL.
    var sql: StaticString { "SELECT depends_on, kind FROM intent_dependency WHERE intent_id = ? ORDER BY depends_on" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
