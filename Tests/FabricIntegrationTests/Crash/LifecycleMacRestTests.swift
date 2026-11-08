import FabricAccount
import FabricCore
import FabricRuntime
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import FabricTestStore
import FabricTestTime
import Testing

/// What the crash matrices' Mac does when it settles (docs/TESTING.md 2 "Processes", CR-W13-168): a process counts as
/// settled while its requests are on the wire, so `LifecycleProcess.settle()` and each round of `LifecycleProcess.quit()`
/// rest only with every exchange each process of the incarnation has on the wire held by the Mac's server, and fail
/// there, naming both counts, when a request is between a process's coordinator and the server, whichever process
/// settles or quits; and a window call the Mac drives runs as a tracked task of the Mac's clock, so no settle reads the
/// Mac at rest while the call is under way.
@Suite(.scratchDirectory)
struct LifecycleMacRestTests {
    /// A signed-in app that settled has its long poll on the wire, and the server holds exactly the requests the app's
    /// coordinator has on the wire: the rest rule's two counts agree at a real rest, and neither is zero.
    @Test func settledAppHasEveryExchangeOnTheWireHeldByTheServer() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .asTuwunel)
        let session = try LifecycleMac.memberSession(of: try mac.model.registerUser("alice"))

        // Act
        let run = try await mac.incarnation { life -> SettledWire in
            let account = try await Self.create(session, in: life)
            let app = try await life.launch(.app)
            try await app.settle(owning: account)
            return SettledWire(exchanges: app.exchanges, parked: mac.server.parked.map(\.request.path))
        }
        let settled = try run.outcome.get()

        // Assert
        #expect(settled.exchanges == LifecycleExchanges(role: .app, onTheWire: settled.parked.count, heldByServer: settled.parked.count))
        #expect(settled.parked.contains(Self.syncPath))
        #expect(mac.ledger.violations == [])
    }

    /// A `/sync` held by a gate no activity tracks, between the app's coordinator and the server, is on the wire but not
    /// at the server; the app looks settled, since a request on the wire is an outside wait. A settle that runs the clock
    /// until the gate holds the next `/sync` (the parked long poll ends on the clock) fails at that rest, with exactly
    /// one exchange on the wire more than the server holds, instead of returning; once the gate hands the request on, the
    /// app settles.
    @Test func requestHeldBetweenTheAppsCoordinatorAndTheServerFailsTheSettle() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .asTuwunel)
        let session = try LifecycleMac.memberSession(of: try mac.model.registerUser("alice"))
        let gate = HandOffGate()

        // Act
        let run = try await mac.incarnation { life -> GatedSettle in
            let account = try await Self.create(session, in: life)
            let app = try await life.launch(.app, through: { gate.transport(over: $0) })
            try await app.settle(owning: account)
            gate.close(holding: Self.syncPath)
            let refused = await Self.refusal { try await app.settle { gate.heldCount > 0 } }
            let parked = mac.server.parked.count
            let held = gate.heldCount
            let released = gate.open()
            let after = await Self.refusal { try await app.settle() }
            return GatedSettle(refused: refused, parked: parked, held: held, released: released, after: after, exchanges: app.exchanges)
        }
        let settle = try run.outcome.get()

        // Assert
        #expect(settle.refused == .unmatched(LifecycleExchanges(role: .app, onTheWire: settle.parked + 1, heldByServer: settle.parked)))
        #expect(settle.held == 1)
        #expect(settle.released == 1)
        #expect(settle.after == .rested)
        #expect(settle.exchanges.onTheWire == settle.exchanges.heldByServer)
        #expect(mac.ledger.violations == [])
    }

    /// Every process of an incarnation rests on the Mac's one clock, so a settle of one process holds all of them to the
    /// rest rule, not only itself. With Bob's app launched on a Mac sharing the server and the clock, a `/sync` of Bob's
    /// held by a gate no activity tracks fails Alice's app's settle at the rest where the gate holds it, with Bob's
    /// counts (one exchange on his wire more than the server holds of it) while Alice's own counts agree; once the gate
    /// hands the request on, Alice's app settles.
    @Test func requestHeldBetweenAnotherProcessOfTheIncarnationAndTheServerFailsTheSettle() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .asTuwunel)
        let session = try LifecycleMac.memberSession(of: try mac.model.registerUser("alice"))
        let bob = try await MemberSeed.signIn("bob", sharingServerOf: mac)
        let gate = HandOffGate()

        // Act
        let run = try await mac.incarnation { life -> NeighbourSettle in
            let account = try await Self.create(session, in: life)
            let app = try await life.launch(.app)
            let bobApp = try await life.launch(.app, on: bob.mac, through: { gate.transport(over: $0) })
            try await app.settle(owning: account)
            try await bobApp.settle(owning: bob.key)
            gate.close(holding: Self.syncPath)
            let refused = await Self.refusal { try await app.settle { gate.heldCount > 0 } }
            let bobs = bobApp.exchanges
            let own = app.exchanges
            let released = gate.open()
            let after = await Self.refusal { try await app.settle() }
            return NeighbourSettle(refused: refused, bobs: bobs, own: own, released: released, after: after)
        }
        let settle = try run.outcome.get()

        // Assert
        #expect(settle.refused == .unmatched(settle.bobs))
        #expect(settle.bobs.onTheWire == settle.bobs.heldByServer + 1)
        #expect(settle.own.isMatched)
        #expect(settle.released == 1)
        #expect(settle.after == .rested)
        #expect(mac.ledger.violations == [])
    }

    /// Each round of a process's quit is a rest of the Mac, so it holds the rest rule as a settle does. An app quit while
    /// a gate no activity tracks holds its `/sync` between its coordinator and the server: its quit cancels the request,
    /// which never reached the server, so the exchange stays on the wire with nothing of it at the server, and the quit
    /// throws at its round with exactly one exchange on the wire more than the server holds, instead of moving the clock
    /// or returning. Once the gate lets the cancelled request go on, the server withdraws it, and the quit, asked again,
    /// ends with nothing on the wire. The settle before the quit runs the clock until the gate holds the next `/sync`
    /// and is refused at that rest, as the test above checks.
    @Test func quitWithARequestHeldBetweenTheAppsCoordinatorAndTheServerFailsItsRest() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .asTuwunel)
        let session = try LifecycleMac.memberSession(of: try mac.model.registerUser("alice"))
        let gate = HandOffGate()

        // Act
        let run = try await mac.incarnation { life -> GatedQuit in
            let account = try await Self.create(session, in: life)
            let app = try await life.launch(.app, through: { gate.transport(over: $0) })
            try await app.settle(owning: account)
            gate.close(holding: Self.syncPath)
            _ = await Self.refusal { try await app.settle { gate.heldCount > 0 } }
            let held = gate.heldCount
            let refused = await Self.refusal { try await app.quit() }
            let atTheRefusal = app.exchanges
            let released = gate.open()
            let after = await Self.refusal { try await app.quit() }
            return GatedQuit(held: held, refused: refused, atTheRefusal: atTheRefusal, released: released, after: after, ended: app.exchanges)
        }
        let quit = try run.outcome.get()

        // Assert
        #expect(quit.held == 1)
        #expect(quit.refused == .unmatched(quit.atTheRefusal))
        #expect(quit.atTheRefusal.onTheWire == quit.atTheRefusal.heldByServer + 1)
        #expect(quit.released == 1)
        #expect(quit.after == .rested)
        #expect(quit.ended == LifecycleExchanges(role: .app, onTheWire: 0, heldByServer: 0))
        #expect(mac.ledger.violations == [])
    }

    /// A window call the Mac drives (`LifecycleProcess.driven`) runs as a tracked task of the Mac's clock under its own
    /// label, busy in the Mac's activity while it runs, so a settle does not read the Mac at rest during it (CR-W13-168:
    /// the rest rule found such a call untracked, mid-hand-off, at a settle).
    @Test func windowCallTheMacDrivesIsBusyInTheMacsActivityWhileItRuns() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .asTuwunel)
        let session = try LifecycleMac.memberSession(of: try mac.model.registerUser("alice"))
        let activity = mac.time.activity

        // Act
        let run = try await mac.incarnation { life -> DrivenCall in
            let account = try await Self.create(session, in: life)
            let app = try await life.launch(.app)
            try await app.settle(owning: account)
            return try await app.driven(Self.callLabel) {
                DrivenCall(label: Activity.currentLabel, busyInTheMac: activity.snapshot?.running.contains(Self.callLabel) ?? false)
            }
        }
        let call = try run.outcome.get()

        // Assert
        #expect(call == DrivenCall(label: Self.callLabel, busyInTheMac: true))
    }

    /// The client API's `/sync` path.
    static let syncPath = "/_matrix/client/v3/sync"

    /// The label of the driven window call.
    static let callLabel = "test.windowCall"

    /// Creates the member account of `session` in a held app of `life`, before any process runs, as a sign-in does.
    static func create(_ session: SignedInSession, in life: LifecycleIncarnation) async throws -> AccountKey {
        let parts = try await life.heldApp()
        let creation = AccountCreation(stores: AppStoreCreation(environment: parts.environment), recovery: parts.environment.creationRecovery)
        return try await creation.create(for: .member(session))
    }

    /// How `settle` ended: at rest, refused by the rest rule, or with another failure.
    private static func refusal(_ settle: () async throws -> Void) async -> SettleEnd {
        do {
            try await settle()
            return .rested
        } catch LifecycleFailure.exchangesUnmatched(let exchanges, _) {
            return .unmatched(exchanges)
        } catch {
            return .failed(String(describing: error))
        }
    }
}

/// How a settle of a `LifecycleProcess` ended.
private enum SettleEnd: Sendable, Equatable {
    /// It came to rest.
    case rested
    /// The rest rule refused the rest with these counts.
    case unmatched(LifecycleExchanges)
    /// It failed otherwise, as described.
    case failed(String)
}

/// A settled app's exchanges, and the paths of the requests parked at the server then.
private struct SettledWire: Sendable {
    /// The app's exchanges on the wire and the server's count of its wire.
    let exchanges: LifecycleExchanges
    /// The parked requests' paths.
    let parked: [String]
}

/// What a settle across a gated `/sync` saw.
private struct GatedSettle: Sendable {
    /// How the settle with the request at the gate ended.
    let refused: SettleEnd
    /// The requests parked at the server then.
    let parked: Int
    /// The requests the gate held then.
    let held: Int
    /// How many the gate handed on when it opened.
    let released: Int
    /// How the settle after it opened ended.
    let after: SettleEnd
    /// The exchanges after that settle.
    let exchanges: LifecycleExchanges
}

/// What a settle of Alice's app saw across a gated `/sync` of Bob's app in the same incarnation.
private struct NeighbourSettle: Sendable {
    /// How Alice's settle with Bob's request at the gate ended.
    let refused: SettleEnd
    /// Bob's exchanges then.
    let bobs: LifecycleExchanges
    /// Alice's exchanges then.
    let own: LifecycleExchanges
    /// How many requests the gate handed on when it opened.
    let released: Int
    /// How Alice's settle after it opened ended.
    let after: SettleEnd
}

/// What a quit across a gated `/sync` saw.
private struct GatedQuit: Sendable {
    /// The requests the gate held before the quit.
    let held: Int
    /// How the quit with the request at the gate ended.
    let refused: SettleEnd
    /// The app's exchanges then.
    let atTheRefusal: LifecycleExchanges
    /// How many the gate handed on when it opened.
    let released: Int
    /// How the quit asked again after it opened ended.
    let after: SettleEnd
    /// The app's exchanges once its quit ended.
    let ended: LifecycleExchanges
}

/// What a driven window call saw of itself while it ran.
private struct DrivenCall: Sendable, Equatable {
    /// Its task's label; `nil` for a task no activity tracks.
    let label: String?
    /// Whether the Mac's activity listed it busy.
    let busyInTheMac: Bool
}
