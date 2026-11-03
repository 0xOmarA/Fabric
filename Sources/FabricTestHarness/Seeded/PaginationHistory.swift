package import FabricCore
internal import FabricJSON
package import Foundation

/// The pagination history of the contract tests (DC 7.4, 7.5, 8.5, 8.8; run-17 I-PAGINATION-REPAIR): a tuwunel database
/// seeded once per machine with four rooms Alice made and Bob wrote, and one server per test process started from a
/// clone of it, which every contract test shares.
///
/// The database is built by `Tests/Peers/seed/seed_pagination_history.py` and cached by `SeedCache` as
/// `.tools/templates/pagination-history-<SHA-256 of the script>/`. Its rooms are fixed, so a test reads the event IDs
/// from the manifest instead of writing 80 messages, 500 events of state history or 51 threads at run time, and needs
/// no nio peer and no registration. The contract tests only read (`/sync`, `/messages`, `/context`, `/event`,
/// `/threads`), so they share the server and act as the same Alice; each keeps its own store and its own proxy
/// listener (`proxy(clock:)`), whose log and counters hold only its own requests.
///
/// The server starts on the first call in a process and runs until the process exits (its stdin lifeline ends it),
/// as the farm's servers do; it takes no slot of `HarnessPool`. A start that fails is forgotten, so the next caller
/// tries again.
///
/// ```swift
/// let history = try await PaginationHistory.shared()
/// let proxy = try await history.proxy(clock: .virtual)
/// let room = history.manifest.permalink.room
/// ```
package struct PaginationHistory: Sendable {
    /// What the seed made.
    package let manifest: PaginationHistoryManifest
    /// The server's own address.
    package let serverURL: URL
    /// The server name of the seeded accounts.
    package let serverName: String
    /// The token users register with on this server (the seeded ones need none).
    package let registrationToken: String
    /// The running server.
    private let process: ManagedProcess
    /// A client of the server.
    private let http: HarnessHTTP

    /// The process's server of the seeded history, started from a clone of the cached database on the first call
    /// (building the cache first when this machine has none for the current script).
    package static func shared() async throws(HarnessFailure) -> PaginationHistory {
        try await PaginationHistoryServer.shared.history()
    }

    /// A proxy listener of the caller's own in front of the server, whose delays wait on `clock` and whose `/sync` long
    /// polls are virtual (`LongPollMode.virtual`), so its counters are the caller's own.
    package func proxy(clock: ProxyClock) async throws(HarnessFailure) -> FaultProxy {
        try await FaultProxy.start(upstream: serverURL, clock: clock, longPoll: .virtual)
    }

    /// A raw request to the server as `account`, or unauthenticated when `account` is `nil`.
    package func request(_ request: RawAdminRequest, as account: TestAccount?) async throws(HarnessFailure) -> RawJSONResponse {
        try await http.send(request, bearer: account?.accessToken)
    }

    /// The last lines of the server's log.
    package func logTail(lines: Int) -> String {
        process.logTail(lines: lines)
    }

    /// Starts a server from a clone of the cached database.
    fileprivate static func start(environment: HarnessEnvironment) async throws(HarnessFailure) -> PaginationHistory {
        let script = environment.peersDirectory.appending(path: "seed/seed_pagination_history.py", directoryHint: .notDirectory)
        let cache = try await SeedCache.folder(named: "pagination-history", script: script, environment: environment)
        let manifest = try PaginationHistoryManifest.read(try SeedCache.manifest(in: cache, name: "pagination-history"))
        let database = cache.appending(path: "db", directoryHint: .isDirectory)
        let configuration = ServerConfiguration(database: .prebuilt(database))
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "pagination-history")
        try TemplateBuilder.clone(database, to: directory.appending(path: "db", directoryHint: .isDirectory))
        let token = UUID().uuidString.lowercased()
        let running = try await TuwunelLauncher(environment: environment).start(
            configuration: configuration, directory: directory, registrationToken: token)
        return PaginationHistory(
            manifest: manifest, serverURL: running.baseURL, serverName: configuration.serverName, registrationToken: token,
            process: running.process, http: HarnessHTTP(baseURL: running.baseURL))
    }
}

/// The single start of the process's pagination-history server.
private actor PaginationHistoryServer {
    /// The process's one.
    static let shared = PaginationHistoryServer()

    /// The start, running or finished.
    private var start: Task<Result<PaginationHistory, HarnessFailure>, Never>?

    /// The running server, after the one start every concurrent caller shares; the start runs in a task of its own,
    /// so a cancelled first caller does not fail the others.
    func history() async throws(HarnessFailure) -> PaginationHistory {
        let running: Task<Result<PaginationHistory, HarnessFailure>, Never>
        if let start {
            running = start
        } else {
            let environment = HarnessEnvironment.current
            running = Task { () async -> Result<PaginationHistory, HarnessFailure> in
                do throws(HarnessFailure) {
                    return .success(try await PaginationHistory.start(environment: environment))
                } catch {
                    return .failure(error)
                }
            }
            start = running
        }
        let outcome = await running.value
        if case .failure = outcome, start == running {
            start = nil
        }
        return try outcome.get()
    }
}

/// The users and rooms the seed made, as its manifest lists them.
package struct PaginationHistoryManifest: Sendable, Equatable {
    /// The account under test, who created every room.
    package let alice: TestAccount
    /// The writer of the history.
    package let bob: TestAccount
    /// The member of the history room who joins and leaves.
    package let carol: TestAccount
    /// Bob's 80 messages.
    package let permalink: SeededRoom
    /// The C23 room: its 400 superseded state events in send order (`events`), its live end last of all.
    package let history: SeededHistoryRoom
    /// Bob's 51 threads and the message after them.
    package let threads: SeededThreadsRoom
    /// Bob's 10 messages and his 10 replies to them.
    package let replies: SeededRepliesRoom

    /// Reads the manifest the seed script wrote, from its bytes.
    static func read(_ bytes: Data) throws(HarnessFailure) -> PaginationHistoryManifest {
        do throws(JSONDecodingError) {
            let root: JSONView
            do {
                root = try JSONDocument.parse(Array(bytes)).root
            } catch {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "pagination-history manifest is JSON")))
            }
            let users = try root.member("users")
            let permalink = try root.member("permalink")
            let history = try root.member("history")
            let threads = try root.member("threads")
            let replies = try root.member("replies")
            return PaginationHistoryManifest(
                alice: try account(try users.member("alice")), bob: try account(try users.member("bob")),
                carol: try account(try users.member("carol")),
                permalink: SeededRoom(room: try permalink.decode(RoomId.self, at: "room"), events: try permalink.decode([EventId].self, at: "events")),
                history: SeededHistoryRoom(
                    room: try history.decode(RoomId.self, at: "room"), stateEvents: try history.decode([EventId].self, at: "state_events"),
                    liveEnd: try history.decode(EventId.self, at: "live_end")),
                threads: SeededThreadsRoom(
                    room: try threads.decode(RoomId.self, at: "room"),
                    threads: try threads.member("threads").elements().map { thread throws(JSONDecodingError) in
                        SeededThread(root: try thread.decode(EventId.self, at: "root"), reply: try thread.decode(EventId.self, at: "reply"))
                    }, after: try threads.decode(EventId.self, at: "after")),
                replies: SeededRepliesRoom(
                    room: try replies.decode(RoomId.self, at: "room"), targets: try replies.decode([EventId].self, at: "targets"),
                    replies: try replies.decode([EventId].self, at: "replies")))
        } catch {
            throw .malformed(what: "pagination-history manifest", reason: "\(error)")
        }
    }

    /// One user of the manifest.
    private static func account(_ user: JSONView) throws(JSONDecodingError) -> TestAccount {
        TestAccount(
            userID: try user.decode(UserId.self, at: "user_id"), deviceID: try user.decode(DeviceId.self, at: "device_id"),
            accessToken: try user.decode(String.self, at: "access_token"), password: try user.decode(String.self, at: "password"))
    }
}

/// A seeded room and its events in server order.
package struct SeededRoom: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Its messages, oldest first.
    package let events: [EventId]
}

/// The C23 room of the seed.
package struct SeededHistoryRoom: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The 400 state events of the rounds (names, topics, power levels, Carol's memberships), in send order; later
    /// state supersedes every one of them.
    package let stateEvents: [EventId]
    /// Bob's last message, the room's live end.
    package let liveEnd: EventId
}

/// One of Bob's threads.
package struct SeededThread: Sendable, Equatable {
    /// The root.
    package let root: EventId
    /// Its one reply.
    package let reply: EventId
}

/// The threads room of the seed.
package struct SeededThreadsRoom: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Bob's threads in send order.
    package let threads: [SeededThread]
    /// Bob's message after the threads, the room's live end.
    package let after: EventId
}

/// The replies room of the seed.
package struct SeededRepliesRoom: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Bob's messages, oldest first.
    package let targets: [EventId]
    /// Bob's replies, the n-th to the n-th target, after every target.
    package let replies: [EventId]
}
