internal import FabricJSON
package import Foundation

/// A running tuwunel process (FabricTestHarness; imports nothing above FabricCore).
///
/// A server of a test's own, for the tests that stop, damage or reconfigure it; a test that only needs tuwunel to
/// answer gets a tenant of a shared server instead (`ServerFarm`). `start` takes a slot of the `HarnessPool`, clones
/// the variant's template database into a numbered run folder, starts the server under its stdin lifeline and returns
/// once it answers `/versions`. `stop` ends the server, puts the slot back into the pool and deletes the folder. Tests
/// that must not leak a server use `withInstance`.
///
/// ```swift
/// try await TuwunelInstance.withInstance(InstanceVariant()) { instance in
///     let alice = try await instance.registerUser(prefix: "alice")
/// }
/// ```
package actor TuwunelInstance {
    /// Base URL, `http://127.0.0.1:<port>`: the server's own address.
    package nonisolated var baseURL: URL { server.serverURL }
    /// The server's own address, `baseURL`: what a test's proxy listener forwards to, named as a tenant's is
    /// (`TestTenant.serverURL`) so fixtures reach either kind of server the same way.
    package nonisolated var serverURL: URL {
        baseURL
    }
    /// Server name of the instance.
    package nonisolated var serverName: String { server.configuration.serverName }
    /// The run folder holding the configuration, database and log.
    package nonisolated let directory: URL
    /// The server process, under its lifeline.
    package nonisolated var process: ManagedProcess { server.process }

    /// Running server used both directly and through tenants of this instance.
    nonisolated let server: FarmServer
    /// The HTTP client for raw requests.
    private let http: HarnessHTTP
    /// The token users register with (a guest upgrade's emulated UIA stage asks for it too).
    package nonisolated var registrationToken: String { server.registrationToken }
    /// The pool slot `stop` gives back.
    private let slot: PoolSlot
    /// Whether the server is up or `stop` already ran.
    private var lifecycle = Lifecycle.running

    /// Wraps a started server.
    private init(server: FarmServer, directory: URL, slot: PoolSlot) {
        self.server = server
        self.directory = directory
        self.slot = slot
        http = HarnessHTTP(baseURL: server.serverURL)
    }

    /// Starts an instance of the variant; waits until it answers `/versions`.
    ///
    /// The instance uses the slot in `slot` when the caller already holds it (a harness self-test with a pool of its
    /// own), else takes one of the shared pool, waiting while all are held; `stop` releases it. A variant tuwunel
    /// would refuse to start with is refused before any slot is taken.
    package static func start(
        _ variant: InstanceVariant = InstanceVariant(), using slot: PoolSlot? = nil
    ) async throws(HarnessFailure) -> TuwunelInstance {
        try await start(variant, using: slot, pool: .shared, environment: .current, phases: .unobserved)
    }

    /// Starts an instance of the variant with the slots of `pool` and the tools of `environment`, reporting each step
    /// of the start to `phases`: the harness's self-tests start a stand-in server on a pool of their own and stop a
    /// start at a chosen step.
    ///
    /// A start whose task is cancelled ends at the next step: whatever it started (the server under its lifeline, the
    /// SSO broker) is stopped and gone before the slot goes back, and the start throws `HarnessFailure.cancelled`, so
    /// a cancelled start never hands out an instance nobody stops.
    static func start(
        _ variant: InstanceVariant, using slot: PoolSlot?, pool: HarnessPool, environment: HarnessEnvironment,
        phases: StartPhaseObserver
    ) async throws(HarnessFailure) -> TuwunelInstance {
        try TuwunelConfiguration.checkStartable(variant.configuration)
        let slot = if let slot { slot } else { await pool.acquire() }
        do throws(HarnessFailure) {
            try await phases.report(.slotTaken, starting: variant.suite)
            let directory = try await pool.allocateDirectory(suite: variant.suite)
            let server = try await FarmServer.launch(variant, in: directory, environment: environment, phases: phases)
            return TuwunelInstance(server: server, directory: directory, slot: slot)
        } catch {
            await slot.release()
            await phases.reached(.slotReturned)
            throw error
        }
    }

    /// Runs `body` against a fresh instance and stops it afterwards, whatever `body` does.
    ///
    /// The failure says which half went wrong: the instance did not start (`InstanceRunFailure.start`) or
    /// `body` threw (`InstanceRunFailure.body`, with the body's own error and the run folder kept for its logs).
    /// `slot` is a slot the caller already holds (see `start(_:using:)`).
    package static func withInstance<Result, Failure: Error>(
        _ variant: InstanceVariant = InstanceVariant(), using slot: PoolSlot? = nil,
        body: (TuwunelInstance) async throws(Failure) -> Result
    ) async throws(InstanceRunFailure<Failure>) -> Result {
        let instance: TuwunelInstance
        do {
            instance = try await start(variant, using: slot)
        } catch {
            throw .start(error)
        }
        let result: Result
        do {
            result = try await body(instance)
        } catch {
            await instance.stop(retaining: .keep)
            throw .body(error)
        }
        await instance.stop()
        return result
    }

    /// Registers a user by raw two-step UIA with the instance's registration token (never through FabricAPI).
    /// A registration whose request never got an answer is begun again under a new name (`SetupRetry`).
    package func registerUser(prefix: String) async throws(HarnessFailure) -> TestAccount {
        let http = http
        let token = registrationToken
        return try await SetupRetry.standard.run("POST /_matrix/client/v3/register") { _ throws(HarnessFailure) in
            let localpart = "\(prefix.lowercased())-\(UUID().uuidString.lowercased().prefix(8))"
            return try await RawUIARegistration(http: http, registrationToken: token)
                .register(localpart: localpart, password: "pw-\(UUID().uuidString.lowercased())")
        }
    }

    /// The server's admin: the operator account its template registered first, whatever the test registered since.
    ///
    /// A variant without the admin room has no admin to act as, and a prebuilt database names no operator.
    package func admin() async throws(HarnessFailure) -> TestAccount {
        try Self.admin(adminRoom: server.configuration.adminRoom, operatorAccount: server.operatorAccount)
    }

    /// The admin of a server whose variant has `adminRoom` and whose database has `operatorAccount`: the operator,
    /// when the variant has the admin room and the database names one. A pure function, so its refusals are checked
    /// without starting a server.
    static func admin(adminRoom: AdminRoom, operatorAccount: OperatorPresence) throws(HarnessFailure) -> TestAccount {
        guard adminRoom == .created else {
            throw .invalidVariant(reason: "this variant has no admin room, so no user is admin")
        }
        switch operatorAccount {
        case .registered(let account):
            return account
        case .unknown:
            throw .invalidVariant(reason: "a prebuilt database names no operator account")
        }
    }

    /// Runs `command` in the admin room as the admin user (the operator of a `GuestAccounts.allowedWithOperator` variant),
    /// for example `users force-leave-room @guest:fabric.test !room:fabric.test` (EI T6): tuwunel executes admin-room
    /// messages that start with `!admin`.
    package func operatorCommand(_ command: String) async throws(HarnessFailure) {
        let admin = try await admin()
        let room = try await adminRoomID()
        let encoded = room.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? room
        let body: JSONValue = ["msgtype": "m.text", "body": .string("!admin \(command)")]
        _ = try await SetupRetry.standard.send(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/rooms/\(encoded)/send/m.room.message/op-\(UUID().uuidString)", body: body),
            bearer: admin.accessToken, through: http)
    }

    /// The admin room's ID, resolved from its `#admins` alias as the admin. Only the operator is a member, so a test
    /// that reads what tuwunel posts there (reports, command answers) reads it as `admin()`, never as its own users.
    package func adminRoomID() async throws(HarnessFailure) -> String {
        let admin = try await admin()
        let alias = "#admins:\(serverName)".addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let path = "/_matrix/client/v3/directory/room/\(alias)"
        let resolved = try await SetupRetry.standard.send(RawAdminRequest(method: .get, path: path), bearer: admin.accessToken, through: http)
            .requiring(status: 200..<300, path: path)
        do {
            return try resolved.document().root.decode(String.self, at: "room_id")
        } catch {
            throw .malformed(what: "the admin room's alias", reason: String(describing: error))
        }
    }

    /// Raw admin request as the admin user.
    package func adminRequest(_ request: RawAdminRequest) async throws(HarnessFailure) -> RawJSONResponse {
        let admin = try await admin()
        return try await SetupRetry.standard.send(request, bearer: admin.accessToken, through: http)
    }

    /// A raw request as `account`, or unauthenticated when `account` is `nil`.
    package func request(_ request: RawAdminRequest, as account: TestAccount?) async throws(HarnessFailure) -> RawJSONResponse {
        try await SetupRetry.standard.send(request, bearer: account?.accessToken, through: http)
    }

    /// Last lines of the server log, attached to failing tests.
    package nonisolated func logTail(lines: Int) -> String {
        process.logTail(lines: lines)
    }

    /// The database path, for tests that inspect or damage the files.
    package nonisolated var databaseDirectory: URL {
        directory.appending(path: "db", directoryHint: .isDirectory)
    }

    /// A tenant of this instance for the harness's own tests: its requests go to `serverURL` (a proxy listener in front
    /// of the instance) and its set-up calls are tried again by `retry`.
    package nonisolated func tenant(test: String, at serverURL: URL, retry: SetupRetry) -> TestTenant {
        TestTenant(server: server, naming: TenantNaming(test: test, ordinal: 0), retry: retry, proxy: serverURL)
    }

    /// Ends the server (its lifeline closes: tuwunel gets `SIGTERM`, then `SIGKILL` after its
    /// `ProcessSpec.lifelineGrace`), and once it is gone puts the slot back into the pool and deletes the instance
    /// folder unless `retaining` keeps it or `FABRIC_KEEP_RUN_DIRS=1` asks to. A cancelled task stops the server all
    /// the same.
    package func stop(retaining: DirectoryRetention = .discard) async {
        guard lifecycle == .running else {
            return
        }
        lifecycle = .stopped
        await TuwunelLauncher.terminate(process)
        await server.broker?.stop()
        await slot.release()
        switch (retaining, HarnessEnvironment.runDirectoryRetention) {
        case (.discard, .discard):
            try? FileManager.default.removeItem(at: directory)
        case (.keep, _), (_, .keep):
            break
        }
    }
}

/// Whether the harness knows a server's operator account.
enum OperatorPresence: Sendable, Equatable {
    /// The template registered this account first.
    case registered(TestAccount)
    /// The database was seeded elsewhere (`DatabaseSource.prebuilt`); no manifest names its admin.
    case unknown
}

/// Where an instance is in its life.
private enum Lifecycle: Sendable, Equatable {
    /// Started and not yet stopped.
    case running
    /// `stop` ran: the slot is back and the folder gone or kept.
    case stopped
}

/// Whether a stopped instance's folder is deleted.
package enum DirectoryRetention: Sendable, Equatable {
    /// Delete it (unless `FABRIC_KEEP_RUN_DIRS=1`).
    case discard
    /// Keep it, for the logs of a failed test.
    case keep
}

/// Why `TuwunelInstance.withInstance` failed.
///
/// A test that wraps its body in an instance needs to tell a harness that could not start a server (an
/// infrastructure problem) from its own assertions and requests failing, so the two are separate cases and the
/// body's error keeps its type.
package enum InstanceRunFailure<Failure: Error>: Error {
    /// The instance did not start, so `body` never ran.
    case start(HarnessFailure)
    /// `body` threw; the instance was stopped with its run folder kept.
    case body(Failure)
}

extension InstanceRunFailure: Equatable where Failure: Equatable {}

/// A step of `TuwunelInstance.start`, reported to its `StartPhaseObserver`.
package enum StartPhase: Sendable {
    /// The slot is taken; nothing else exists yet.
    case slotTaken
    /// The run folder exists and holds the cloned database.
    case cloned
    /// The server process runs under its lifeline; it has not logged its listening address yet.
    case launched(ManagedProcess)
    /// The server logged its listening address; its `/versions` was not asked yet.
    case listening(ManagedProcess)
    /// The server answered `/versions`; the start has not returned the instance yet.
    case answered(ManagedProcess)
    /// A failed or cancelled start gave its slot back, after stopping everything it started.
    case slotReturned
}

/// Where `TuwunelInstance.start` reports its steps (`StartPhase`).
///
/// The harness's lifeline self-tests stop a start at each step (the observer suspends there while the test cancels
/// the start) and check that nothing outlives the cancelled start, which a test that cancelled after a real-time pause
/// only hit by chance. Every other start is `unobserved`.
package struct StartPhaseObserver: Sendable {
    /// Called at each step, on the starting task; the start goes on when it returns.
    let reached: @Sendable (StartPhase) async -> Void

    /// An observer that `reached` is called by at each step.
    package init(reached: @escaping @Sendable (StartPhase) async -> Void) {
        self.reached = reached
    }

    /// The observer of every start outside the self-tests: it does nothing.
    package static let unobserved = StartPhaseObserver { _ in }

    /// Reports `phase` of the start of the server named `what`, then ends the start when its task was cancelled
    /// meanwhile, so a cancelled start stops at the step it reached instead of going on to hand out an instance.
    func report(_ phase: StartPhase, starting what: String) async throws(HarnessFailure) {
        await reached(phase)
        guard !Task.isCancelled else {
            throw .cancelled(what: "the start of the server of \(what)")
        }
    }
}
