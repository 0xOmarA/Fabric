internal import FabricCore
internal import FabricJSON
package import Foundation

/// A running tuwunel process (FabricTestHarness; imports nothing above FabricCore).
///
/// `start` takes a slot (from the test's `SlotReservation` when it has one, else from the `HarnessPool`),
/// clones the variant's template database into a numbered run folder, starts the server under its stdin
/// lifeline and returns once it answers `/versions`. `stop` ends the server, puts the slot back where it came
/// from and deletes the folder. Tests that must not leak a server use `withInstance`.
///
/// Under the fault-matrix sweep (`HarnessEnvironment.profileSweep`) the instance also runs a `FaultProxy` in front
/// of the server with the sweep's profile scoped to Fabric's requests, and `baseURL` is the proxy's address, so
/// every Fabric client of every suite sees the profiled server while nio and the harness's own registration and
/// admin requests (which go to `serverURL`) see tuwunel as it is.
///
/// ```swift
/// try await TuwunelInstance.withInstance(InstanceVariant()) { instance in
///     let alice = try await instance.registerUser(prefix: "alice")
/// }
/// ```
package actor TuwunelInstance {
    /// Base URL, `http://127.0.0.1:<port>`: the server, or under a sweep the proxy in front of it.
    package nonisolated let baseURL: URL
    /// The server's own address, never behind the sweep's proxy.
    package nonisolated let serverURL: URL
    /// Server name of the instance.
    package nonisolated let serverName: String
    /// The run folder holding the configuration, database and log.
    package nonisolated let directory: URL
    /// The server process, under its lifeline.
    package nonisolated let process: ManagedProcess

    /// The variant the instance runs.
    private let variant: InstanceVariant
    /// The HTTP client for raw requests.
    private let http: HarnessHTTP
    /// The token users register with (a guest upgrade's emulated UIA stage asks for it too).
    package nonisolated let registrationToken: String
    /// The pool slot and where it goes back on stop.
    private let slot: SlotLease
    /// The client registration and callback relay of a legacy SSO variant; `nil` for every other variant.
    private let broker: SSOBroker?
    /// The server's admin: the operator account its template registered, or why there is none.
    private let operatorAccount: OperatorPresence
    /// Whether the server is up or `stop` already ran.
    private var lifecycle = Lifecycle.running
    /// The sweep's proxy in front of the server, absent outside a sweep.
    private let sweepProxy: FaultProxy?

    /// Wraps a started server.
    private init(
        variant: InstanceVariant, directory: URL, running: TuwunelLauncher.Running, slot: SlotLease, broker: SSOBroker?,
        sweepProxy: FaultProxy?, operatorAccount: OperatorPresence
    ) {
        self.variant = variant
        self.operatorAccount = operatorAccount
        self.directory = directory
        process = running.process
        baseURL = sweepProxy?.url ?? running.baseURL
        serverURL = running.baseURL
        self.sweepProxy = sweepProxy
        serverName = variant.serverName
        http = HarnessHTTP(baseURL: running.baseURL)
        registrationToken = running.configuration.registrationToken
        self.slot = slot
        self.broker = broker
    }

    /// Starts an instance of the variant; waits until it answers `/versions`.
    ///
    /// The instance uses the slot in `slot` when the caller already holds it (a timing test that holds every
    /// slot so no other test competes for the machine), else borrows one of the task's `SlotReservation` (failing
    /// with `HarnessFailure.reservationExhausted` when the test already runs as many servers as it reserved),
    /// else takes one of the pool, waiting while all are held. `stop` puts it back where it came from. A variant
    /// tuwunel would refuse to start with is refused before any slot is taken.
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
        let slot = try await SlotLease.take(handedIn: slot, from: pool)
        do throws(HarnessFailure) {
            try await phases.report(.slotTaken, starting: variant.suite)
            let directory = try await pool.allocateDirectory(suite: variant.suite)
            let launcher = TuwunelLauncher(environment: environment)
            let source = try await databaseSource(for: variant, environment: environment)
            try TemplateBuilder.clone(source.database, to: directory.appending(path: "db", directoryHint: .isDirectory))
            try await phases.report(.cloned, starting: variant.suite)
            let token = UUID().uuidString.lowercased()
            let broker = try await brokerIfNeeded(for: variant)
            do throws(HarnessFailure) {
                let placement = try await SweepPlacement.of(variant, in: environment)
                let running = try await launcher.start(
                    configuration: variant.configuration, directory: directory, registrationToken: token, identityProvider: broker?.settings,
                    advertised: placement.advertised, phases: phases)
                let proxy: FaultProxy?
                do throws(HarnessFailure) {
                    try await phases.report(.answered(running.process), starting: variant.suite)
                    try await broker?.connect(to: running.baseURL)
                    proxy = try await sweepProxy(in: environment, upstream: running.baseURL, placement: placement)
                } catch {
                    await TuwunelLauncher.terminate(running.process)
                    throw error
                }
                return TuwunelInstance(
                    variant: variant, directory: directory, running: running, slot: slot, broker: broker, sweepProxy: proxy,
                    operatorAccount: source.operatorAccount)
            } catch {
                await broker?.stop()
                throw error
            }
        } catch {
            await slot.end()
            await phases.reached(.slotReturned)
            throw error
        }
    }

    /// The client registration and callback relay a legacy SSO variant needs before its server starts.
    private static func brokerIfNeeded(for variant: InstanceVariant) async throws(HarnessFailure) -> SSOBroker? {
        switch variant.sso {
        case .none: nil
        case .upstream(let issuer): try await SSOBroker.prepare(issuer: issuer)
        }
    }

    /// Builds the template database of `variant` now, so the next `start` of it only clones, and returns its folder
    /// (a variant whose `DatabaseSource.prebuilt` names it, as an exit-test child of the same run does). A
    /// variant whose database comes from a prebuilt folder has nothing to build.
    @discardableResult
    package static func prepareTemplate(for variant: InstanceVariant) async throws(HarnessFailure) -> URL {
        try await databaseSource(for: variant, environment: HarnessEnvironment.current).database
    }

    /// Runs `body` against a fresh instance and stops it afterwards, whatever `body` does.
    ///
    /// The failure says which half went wrong: the instance did not start (`InstanceRunFailure.start`) or
    /// `body` threw (`InstanceRunFailure.body`, with the body's own error and the run folder kept for its logs).
    /// `slot` is a slot the caller already holds (see `start(_:using:)`), as a timing test inside
    /// `HarnessPool.withEverySlot` hands in.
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
    package func registerUser(prefix: String) async throws(HarnessFailure) -> TestAccount {
        let localpart = "\(prefix.lowercased())-\(UUID().uuidString.lowercased().prefix(8))"
        return try await RawUIARegistration(http: http, registrationToken: registrationToken)
            .register(localpart: localpart, password: "pw-\(UUID().uuidString.lowercased())")
    }

    /// The server's admin: the operator account its template registered first, whatever the test registered since.
    ///
    /// A variant without the admin room has no admin to act as, and a prebuilt database names no operator.
    package func admin() async throws(HarnessFailure) -> TestAccount {
        try Self.admin(adminRoom: variant.adminRoom, operatorAccount: operatorAccount)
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
        _ = try await http.send(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/rooms/\(encoded)/send/m.room.message/op-\(UUID().uuidString)", body: body),
            bearer: admin.accessToken)
    }

    /// The admin room's ID, resolved from its `#admins` alias as the admin. Only the operator is a member, so a test
    /// that reads what tuwunel posts there (reports, command answers) reads it as `admin()`, never as its own users.
    package func adminRoomID() async throws(HarnessFailure) -> String {
        let admin = try await admin()
        let alias = "#admins:\(variant.serverName)".addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let path = "/_matrix/client/v3/directory/room/\(alias)"
        let resolved = try await http.send(RawAdminRequest(method: .get, path: path), bearer: admin.accessToken)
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
        return try await http.send(request, bearer: admin.accessToken)
    }

    /// A raw request as `account`, or unauthenticated when `account` is `nil`.
    package func request(_ request: RawAdminRequest, as account: TestAccount?) async throws(HarnessFailure) -> RawJSONResponse {
        try await http.send(request, bearer: account?.accessToken)
    }

    /// Last lines of the server log, attached to failing tests.
    package nonisolated func logTail(lines: Int) -> String {
        process.logTail(lines: lines)
    }

    /// The database path, for tests that inspect or damage the files.
    package nonisolated var databaseDirectory: URL {
        directory.appending(path: "db", directoryHint: .isDirectory)
    }

    /// Ends the server (its lifeline closes: tuwunel gets `SIGTERM`, then `SIGKILL` after
    /// its `ProcessSpec.lifelineGrace`), and once it is gone puts the slot back (into the test's reservation or the
    /// pool) and deletes the instance folder unless `retaining` keeps it or `FABRIC_KEEP_RUN_DIRS=1` asks to. A
    /// cancelled task stops the server all the same.
    package func stop(retaining: DirectoryRetention = .discard) async {
        guard lifecycle == .running else {
            return
        }
        lifecycle = .stopped
        await sweepProxy?.stop()
        await TuwunelLauncher.terminate(process)
        await broker?.stop()
        await slot.end()
        switch (retaining, HarnessEnvironment.runDirectoryRetention) {
        case (.discard, .discard):
            try? FileManager.default.removeItem(at: directory)
        case (.keep, _), (_, .keep):
            break
        }
    }

    /// The sweep's proxy in front of `upstream`, or `nil` outside a sweep; a refused sweep value fails the start.
    private static func sweepProxy(
        in environment: HarnessEnvironment, upstream: URL, placement: SweepPlacement
    ) async throws(HarnessFailure) -> FaultProxy? {
        switch environment.profileSweep {
        case .off:
            return nil
        case .refused(let value):
            throw .invalidVariant(reason: "FABRIC_PROXY_PROFILE=\(value) names no proxy profile")
        case .on(let profile):
            let proxy = try await FaultProxy.start(upstream: upstream, port: placement.proxyPort)
            do throws(HarnessFailure) {
                try await proxy.setProfiles([profile], for: .userAgentPrefix(ProfileSweep.fabricUserAgentPrefix))
            } catch {
                await proxy.stop()
                throw error
            }
            return proxy
        }
    }

    /// The database to clone for `variant` and its operator: for a template database, the template built once per
    /// machine and tuwunel binary (`TemplateStore`).
    private static func databaseSource(
        for variant: InstanceVariant, environment: HarnessEnvironment
    ) async throws(HarnessFailure) -> DatabaseStart {
        switch variant.database {
        case .prebuilt(let folder):
            return DatabaseStart(database: folder, operatorAccount: .unknown)
        case .freshTemplate:
            let template = try await TemplateStore.shared.template(for: variant.configuration, environment: environment)
            return DatabaseStart(database: template.database, operatorAccount: .registered(template.operatorAccount))
        }
    }
}

/// The database an exclusive instance starts from and the admin it has.
private struct DatabaseStart: Sendable {
    /// The folder to clone.
    let database: URL
    /// The operator account in it.
    let operatorAccount: OperatorPresence
}

/// Whether the harness knows a server's operator account.
enum OperatorPresence: Sendable, Equatable {
    /// The template registered this account first.
    case registered(TestAccount)
    /// The database was seeded elsewhere (`DatabaseSource.prebuilt`); no manifest names its admin.
    case unknown
}

/// Where the sweep's proxy listens and what the server advertises: a server whose variant must know its URL before
/// it starts (`Listening.reserved`: native OAuth names it in its metadata) advertises the proxy's reserved port, so
/// clients that follow the metadata stay behind the profile; any other server advertises itself and its proxy takes
/// an ephemeral port.
private struct SweepPlacement: Sendable {
    /// What the server advertises.
    let advertised: AdvertisedAddress
    /// The proxy's port, `nil` for an ephemeral one.
    let proxyPort: UInt16?

    /// The placement for `variant` in `environment`.
    static func of(_ variant: InstanceVariant, in environment: HarnessEnvironment) async throws(HarnessFailure) -> SweepPlacement {
        guard case .on = environment.profileSweep, variant.listening == .reserved else {
            return SweepPlacement(advertised: .ownAddress, proxyPort: nil)
        }
        let port = try await PortReservation.reserve()
        guard let url = URL(string: "http://127.0.0.1:\(port)") else {
            throw .portUnavailable(reason: "port \(port) does not form a URL")
        }
        return SweepPlacement(advertised: .proxy(url), proxyPort: port)
    }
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
