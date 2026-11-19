import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// The departure of EI 1.34 over the window's composed parts: `OwnerOperations` over the shown account's owner (the
/// production runner), the process's registry watched through `RegistrySessionWatch` and the process's logout journal.
/// Another device or an administrator removing this device while the operation's intent cannot have sent anything that
/// takes effect is not the departure: the journal is not entered, and the user is not told the account was deactivated
/// or every session signed out.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountDepartureCompositionTests {
    /// Deactivation parks for the password the server's challenge asks for, and this device is removed while the sheet
    /// waits; the password the user types just then is not applied. Nothing that can take effect left (the challenge
    /// answered the only request), so the departure enters nothing and says the session ended elsewhere.
    ///
    /// The departure runs as a tracked task of the scene and its sheet parks at the sheet's wait, so a sheet never asked
    /// fails the wait for it once the scene is at rest. The sheet gets the password the moment the departure, having
    /// read the removal, cancels the run waiting on it, whether or not the owner has stopped yet.
    @Test func deviceRemovedWhileDeactivationWaitsForThePasswordEntersNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let scene = open.scene
        let parts = try DepartureParts(open)
        let path = "/_matrix/client/v3/account/deactivate"
        scene.transport.answer(.post, path, status: 401, body: SettingsCompositionTests.passwordChallenge)
        scene.transport.answer(.get, SettingsCompositionTests.authMetadataPath, status: 404, body: SettingsCompositionTests.noOAuth)
        let sheet = ParkedSheet(answering: .password(Passphrase("correct horse")), at: .runCancelled)
        let departure = parts.departure
        let consent = DestructiveConsent(confirming: .account(parts.account))
        let deactivation = scene.begin("test.deactivate") {
            await departure.depart(DeactivateAccountOperation(erasure: .keepContent), consent: consent, responder: sheet)
        }
        await scene.settle { sheet.wasAsked }

        // Act
        _ = try await scene.settled(throwing: { try await AccountRetirement(registry: parts.registry).retire(parts.account, reason: .deviceRevoked(.hardLogout)) })
        let ended = await scene.result(of: deactivation)
        let stage = try await parts.stage()
        let deactivations = scene.transport.count(.post, path)
        await open.close()

        // Assert
        #expect(ended == .sessionEndedElsewhere(.retired(.deviceRevoked(.hardLogout))))
        #expect(stage == .retired(.deviceRevoked(.hardLogout)))
        #expect(deactivations == 1)
    }

    /// "Sign out everywhere" is queued in `.serial(.accountSecurity)` behind a session sign-out that waits for its
    /// password, and this device is removed then: the engine never started it, so `/logout/all` is never sent, the
    /// departure enters nothing and says the session ended elsewhere.
    ///
    /// Both operations run as tracked tasks of the scene and the head's sheet parks at the sheet's wait, so each wait
    /// here ends when its condition holds or fails once the scene is at rest, whichever task the scheduler runs first.
    /// Once the departure ended, the head's run is cancelled and its sheet answered, so it ends as a run whose user left
    /// it, reading the store, rather than writing an answer to an owner the retirement may already have stopped.
    @Test func deviceRemovedWhileSignOutEverywhereIsQueuedEntersNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let scene = open.scene
        let parts = try DepartureParts(open)
        let transport = scene.transport
        transport.answer(.post, "/_matrix/client/v3/delete_devices", status: 401, body: SettingsCompositionTests.passwordChallenge)
        transport.answer(.post, "/_matrix/client/v3/logout/all", status: 200, body: "{}")
        transport.answer(.get, SettingsCompositionTests.authMetadataPath, status: 404, body: SettingsCompositionTests.noOAuth)
        let head = ParkedSheet()
        let operations = parts.operations
        let departure = parts.departure
        let surface = open.session.surface
        let consent = DestructiveConsent(confirming: .account(parts.account))
        let old = try DeviceId("OLDLAPTOP")
        let headRun = scene.begin("test.deleteDevices") { await operations.run(DeleteDevicesOperation(devices: [old]), responder: head) }
        await scene.settle { head.wasAsked }
        let signOut = scene.begin("test.signOutEverywhere") {
            await departure.depart(LogoutAllOperation(), consent: consent, responder: ParkedSheet())
        }
        let queued = await scene.committed(feed: surface.feed) { () async -> Int? in
            let live = await Self.liveIntents(of: LogoutAllOperation.kindID, in: surface.readers)
            return live > 0 ? live : nil
        }

        // Act
        _ = try await scene.settled(throwing: { try await AccountRetirement(registry: parts.registry).retire(parts.account, reason: .deviceRevoked(.hardLogout)) })
        let ended = await scene.result(of: signOut)
        headRun.cancel()
        head.answer()
        _ = await scene.result(of: headRun)
        let stage = try await parts.stage()
        let logouts = transport.count(.post, "/_matrix/client/v3/logout/all")
        await open.close()

        // Assert
        #expect(queued == 1)
        #expect(ended == .sessionEndedElsewhere(.retired(.deviceRevoked(.hardLogout))))
        #expect(stage == .retired(.deviceRevoked(.hardLogout)))
        #expect(logouts == 0)
    }

    /// The order the integration test `deactivationFromSettingsThroughThePasswordStageEntersTheJournal` met once on a
    /// loaded Mac, forced at the wire: the deactivation's password answer is out and its 200 held, the server's end of the
    /// session reaches the registry first, as it would after sync rejects the old token. The test waits for the owner to
    /// begin retirement while the POST is still held. The teardown starts no request and lets the one on the wire record
    /// its answer, and the departure waits for the run's own answer, so it enters the journal confirmed, with the receipt
    /// the answer carries. The scene passes only short waits before releasing the 200 within the teardown's bound;
    /// cancelled sleepers can still unwind, including the request's deadline watch. Before, the teardown cancelled the request and the session's end cancelled
    /// the run, and the person who had deactivated their account was told the server didn't confirm it and to sign in
    /// on another device to check.
    @Test func aDeactivationAnsweredAfterTheSessionEndedIsConfirmedWithItsReceipt() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let scene = open.scene
        let parts = try DepartureParts(open)
        let coordinator = try #require(open.composition.process?.runtime.coordinator)
        let path = "/_matrix/client/v3/account/deactivate"
        scene.transport.answer(.get, SettingsCompositionTests.authMetadataPath, status: 404, body: SettingsCompositionTests.noOAuth)
        scene.transport.answerOnce(.post, path, status: 401, body: SettingsCompositionTests.passwordChallenge)
        scene.transport.hold(.post, path)
        let sheet = ParkedSheet(answering: .password(Passphrase("correct horse")))
        let departure = parts.departure
        let consent = DestructiveConsent(confirming: .account(parts.account))
        let deactivation = scene.begin("test.deactivate") {
            await departure.depart(DeactivateAccountOperation(erasure: .keepContent), consent: consent, responder: sheet)
        }
        await scene.settle { sheet.wasAsked }
        sheet.answer()
        let request = "\(HTTPMethod.post) \(path)"
        await scene.settle { scene.transport.heldKeys.contains(request) }
        let heldAt = scene.time.timeSource.continuousNow
        _ = try await scene.settled(throwing: { try await AccountRetirement(registry: parts.registry).retire(parts.account, reason: .deviceRevoked(.hardLogout)) })
        await scene.settle(untilAsync: { await coordinator.state(of: parts.account) == .yielding(.retired) })
        await scene.settle { open.window.session == nil }

        // Act
        let answerWasStillHeld = scene.transport.heldKeys.contains(request)
        let heldFor = heldAt.duration(to: scene.time.timeSource.continuousNow)
        scene.transport.answerOnce(.post, path, status: 200, body: #"{"id_server_unbind_result":"no-support"}"#)
        let ended = await scene.result(of: deactivation)
        let stage = try await parts.stage()
        let loggingOut = if case .loggingOut = stage { true } else { false }
        let deactivations = scene.transport.count(.post, path)
        await open.close()

        // Assert
        #expect(answerWasStillHeld)
        #expect(heldFor < AccountRuntime.wireSettleBound)
        #expect(ended == .journalEntered(.loggingOut(.stoppingOwners), .identityServerUnbind(.noSupport)))
        #expect(loggingOut)
        #expect(deactivations == 2)
    }

    /// The number of live intents of `kind` in the account's store.
    nonisolated static func liveIntents(of kind: IntentKindID, in readers: ReaderPool) async -> Int {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in
                try snapshot.query(LiveIntentsOfKind.all, kind.rawValue).count
            }.value
        } catch {
            Issue.record("the intents could not be read: \(error)")
            return 0
        }
    }
}

/// The departure's parts over a launched window.
struct DepartureParts: Sendable {
    /// The shown account.
    let account: AccountKey
    /// The process's registry.
    let registry: AccountRegistry
    /// The production runner over the account's owner.
    let operations: OwnerOperations
    /// The departure over the runner, the registry's watch and the process's journal.
    let departure: AccountDeparture

    /// The parts of `open`'s shown account.
    @MainActor
    init(_ open: OpenWindow) throws {
        let process = try #require(open.composition.process)
        let surface = open.session.surface
        account = surface.key
        registry = process.registry
        operations = OwnerOperations(
            owner: surface.owner, readers: surface.readers, feed: surface.feed,
            context: UIAContext(homeserver: surface.account.homeserver, user: .user(surface.account.userId.rawValue)), opener: RecordedPages())
        departure = AccountDeparture(
            account: surface.key, runner: operations, journal: process.runtime.journal,
            session: RegistrySessionWatch(registry: process.registry, signals: process.signals), time: process.environment.time)
    }

    /// The account's registry stage.
    func stage() async throws -> AccountStage {
        guard case .found(let row) = try await registry.account(account) else {
            throw DepartureCompositionError.accountMissing
        }
        return row.stage
    }
}

/// Why a departure composition test could not read what it checks.
enum DepartureCompositionError: Error {
    /// The registry no longer names the account.
    case accountMissing
}

/// A sheet the user answers only once the run asking it is cancelled, with a password typed just then.
final class LateSheet: UIAResponder {
    /// Yields once when the sheet is first asked.
    private let asks: AsyncStream<Void>
    /// The continuation of `asks`.
    private let ask: AsyncStream<Void>.Continuation
    /// Never yields; its iteration ends with the task's cancellation.
    private let unanswered: AsyncStream<Void>
    /// Kept so `unanswered` never finishes by itself.
    private let held: AsyncStream<Void>.Continuation

    /// A sheet not yet asked.
    init() {
        (asks, ask) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        (unanswered, held) = AsyncStream.makeStream(of: Void.self)
    }

    /// Returns once the sheet was asked.
    func asked() async {
        for await _ in asks {
            return
        }
    }

    /// Waits until the asking task is cancelled, then answers with a password.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        ask.yield()
        for await _ in unanswered {}
        return .password(Passphrase("correct horse"))
    }
}

/// The live intents of one kind.
enum LiveIntentsOfKind: StoreQuery {
    /// Pending, awaiting, parked or failed rows of the kind.
    case all

    /// The kind ID.
    typealias Bindings = String
    /// The intent ID.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = ? AND state IN (1, 2, 3, 5)" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}
