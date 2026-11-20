import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
@testable import FabricRuntime
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Testing

/// A guest's upgrade through the production runtime (EI 1.36 steps 1 to 6, T7, T8; DC 9.10), against a `ServerModel`
/// whose upgrade rules `FakeServerModelInteropTests` checks against tuwunel (`GuestWorld`): an answer that changes
/// nothing ends typed and leaves the guest a guest that is still owned and syncing, and an in-place upgrade makes the
/// owner re-compose as a member that confirms its identity gate with the rollback marker. The runtime settles after
/// each attempt; no clock moves.
@Suite(.serialized, .scratchDirectory)
struct GuestUpgradeTests {
    /// Acquisition reads an empty upgrade journal without claiming the guest's queue, even when other work holds it.
    @Test func recoveryWithAnEmptyJournalDoesNotWaitForTheGuestQueue() async throws {
        // Arrange
        let world = try await GuestWorld.make(role: .app, versions: ["v1.19"])
        let launch = try await world.launch()
        let queue = world.unit.environment.guestUpgrades
        let held = ClockFreeLatch()
        let finished = EventLatch()
        let busy = world.time.activity.root("test.guestQueue") {
            await queue.run(for: world.key) { await held.pass() }
        }
        await held.untilHeld(atLeast: 1)

        // Act
        let upgrade = launch.runtime.guestUpgrade(authenticator: NoBrowserAvailable())
        let recovery = world.time.activity.root("test.guestRecovery") {
            let outcome = await upgrade.recover(world.key)
            finished.open()
            return outcome
        }
        await world.settle()
        let endedWhileHeld = finished.isOpen
        held.open()
        _ = await busy.value
        let outcome = await recovery.value
        await launch.quit()

        // Assert
        #expect(endedWhileHeld)
        #expect(outcome == .nothingToDo)
    }

    /// tuwunel ignores `guest_access_token` and refuses the guest's own localpart with 400 `M_USER_IN_USE` before any
    /// stage (T7, the model's `asTuwunel`): the outcome is `notOffered` after exactly one `/register`, answered 400; the
    /// store keeps no journal row, its credentials stay a guest's and its gate stays confirmed on local evidence; the
    /// registry holds the one row, a guest's and active; the owner stays owning (no state after the attempt) and its
    /// next `/sync` waits at the server.
    @Test func registerAnsweredUserInUseBeforeAnyStageIsNotOfferedAndChangesNothing() async throws {
        // Arrange
        let world = try await GuestWorld.make(role: .app, versions: ["v1.1", "v1.2", "v1.19"], upgrade: .asTuwunel)
        let launch = try await world.launch()
        let statesBefore = launch.recorder.history.count
        let start = world.server.exchanges.count

        // Act
        let outcome = await launch.upgrade(answering: .registrationToken("model-registration-token"))
        let registers = world.server.exchanges.dropFirst(start).filter { $0.request.method == .post && $0.request.path == GuestUpgradeTests.register }
        let reading = try await launch.upgradeReading()
        let rows = try await world.unit.registry.accounts()
        let statesAfter = Array(launch.recorder.history.dropFirst(statesBefore))
        let syncWaits = world.server.parked.filter { world.isGuestDevice($0.request) && $0.request.path == GuestUpgradeTests.sync }.count
        await launch.quit()
        world.server.shutDown()

        // Assert
        #expect(outcome == .notOffered)
        #expect(registers.map(\.disposition) == [.answered(status: 400, by: .route("model.register"))])
        #expect(reading == GuestUpgradeReading(journal: .none, credentialsAccess: GuestUpgradeTests.guestCode, gateBasis: GuestUpgradeTests.localEvidence))
        #expect(rows.map(\.key) == [world.key])
        #expect(rows.map(\.access) == [.guest])
        #expect(rows.map(\.stage) == [.active])
        #expect(statesAfter == [])
        #expect(syncWaits == 1)
    }

    /// Answers that leave the guest a guest, each ending typed with nothing changed: a server whose `whoami` does not
    /// call the token a guest's, or whose login flows prefer OAuth, gets no `/register` and the outcome `notOffered`; a
    /// refusal before any stage (`M_GUEST_ACCESS_FORBIDDEN`, `M_FORBIDDEN`) is `notOffered` after one `/register`; an
    /// answer naming the guest's own session whose `whoami` still says guest is `notUpgraded`; a cancelled stage is
    /// `failed`. Afterwards there is no journal row, the credentials and the registry row are a guest's, the gate stays on
    /// local evidence, the owner stays owning and its next `/sync` waits at the server.
    @Test(arguments: UnchangedUpgrade.allCases)
    func upgradeAnswersThatChangeNothingEndTypedAndKeepTheGuestOwned(_ answer: UnchangedUpgrade) async throws {
        // Arrange
        let world = try await GuestWorld.make(role: .app, versions: ["v1.1", "v1.2", "v1.19"], upgrade: answer.serverUpgrade)
        let launch = try await world.launch()
        answer.script(world)
        let statesBefore = launch.recorder.history.count
        let start = world.server.exchanges.count

        // Act
        let outcome = await launch.upgrade(answering: answer.stageAnswer)
        let registers = world.server.exchanges.dropFirst(start).filter { $0.request.method == .post && $0.request.path == GuestUpgradeTests.register }.count
        let reading = try await launch.upgradeReading()
        let rows = try await world.unit.registry.accounts()
        let statesAfter = Array(launch.recorder.history.dropFirst(statesBefore))
        let syncWaits = world.server.parked.filter { world.isGuestDevice($0.request) && $0.request.path == GuestUpgradeTests.sync }.count
        await launch.quit()
        world.server.shutDown()

        // Assert
        #expect(outcome == answer.expectedOutcome)
        #expect(registers == answer.expectedRegisters)
        #expect(reading == GuestUpgradeReading(journal: .none, credentialsAccess: GuestUpgradeTests.guestCode, gateBasis: GuestUpgradeTests.localEvidence))
        #expect(rows.map(\.access) == [.guest])
        #expect(rows.map(\.stage) == [.active])
        #expect(statesAfter == [])
        #expect(syncWaits == 1)
    }

    /// In place with the old token kept (tuwunel's behaviour when an operator gives a guest a password, T8, the model's
    /// emulation): the outcome is `upgraded`; the registry holds the one row, same key and device, now a member's and
    /// active; the owner yielded for the access change (never as `requested`) and owns again; the member owner's first
    /// lease deleted the journal, holds member credentials, sent exactly one account-data write, the rollback marker, and
    /// confirmed its gate with it.
    @Test func anInPlaceUpgradeRecomposesTheOwnerAsAMemberThatConfirmsItsGateWithTheMarker() async throws {
        // Arrange
        let world = try await GuestWorld.make(role: .app, versions: ["v1.1", "v1.2", "v1.19"], upgrade: .inPlace(.kept))
        let launch = try await world.launch()
        let statesBefore = launch.recorder.history.count
        let start = world.server.exchanges.count

        // Act
        let outcome = await launch.upgrade(answering: .registrationToken("model-registration-token"))
        let reading = try await launch.upgradeReading()
        let rows = try await world.unit.registry.accounts()
        let states = Array(launch.recorder.history.dropFirst(statesBefore))
        let accountDataWrites = world.guestRequests(from: start).filter { $0.method == .put && $0.path.contains("/account_data/") }.map(\.path)
        await launch.quit()
        world.server.shutDown()

        // Assert
        #expect(outcome == .upgraded)
        #expect(rows.map(\.key) == [world.key])
        #expect(rows.map(\.deviceId) == [world.guest.deviceId])
        #expect(rows.map(\.access) == [.member])
        #expect(rows.map(\.stage) == [.active])
        #expect(states.contains(.yielding(.accessChanged)))
        #expect(!states.contains(.yielding(.requested)))
        #expect(states.last?.isOwning == true)
        #expect(reading == GuestUpgradeReading(journal: .none, credentialsAccess: GuestUpgradeTests.memberCode, gateBasis: GuestUpgradeTests.serverMarker))
        #expect(accountDataWrites.count == 1)
        #expect(accountDataWrites.allSatisfy { $0.contains("/account_data/app.fabric.rollback_markers") })
    }

    /// `GET /login` answered 502 once, a passing failure that says nothing about the server: the attempt ends `failed`
    /// with that failure, so the sheet offers Try Again, never `notOffered` ("this server can't turn guest accounts into
    /// full accounts" with Create New Account…); no `/register` went out, no journal row is left and the guest stays a
    /// guest. The Try Again that follows, `GET /login` readable again, upgrades.
    @Test
    func aLoginFlowsReadThatFailsForAPassingReasonIsAFailureNotARefusal() async throws {
        // Arrange
        let world = try await GuestWorld.make(role: .app, versions: ["v1.1", "v1.2", "v1.19"], upgrade: .inPlace(.kept))
        let launch = try await world.launch()
        world.server.enqueue(.response(.json(status: 502, [:])), for: GuestWorld.loginFlows)
        let start = world.server.exchanges.count

        // Act
        let first = await launch.upgrade(answering: .registrationToken("model-registration-token"))
        let registers = world.server.exchanges.dropFirst(start).filter { $0.request.method == .post && $0.request.path == GuestUpgradeTests.register }.count
        let reading = try await launch.upgradeReading()
        let again = await launch.upgrade(answering: .registrationToken("model-registration-token"))
        let rows = try await world.unit.registry.accounts()
        await launch.quit()
        world.server.shutDown()

        // Assert
        #expect(first == .failed(.network(.serverUnavailable(status: 502))))
        #expect(registers == 0)
        #expect(reading == GuestUpgradeReading(journal: .none, credentialsAccess: GuestUpgradeTests.guestCode, gateBasis: GuestUpgradeTests.localEvidence))
        #expect(again == .upgraded)
        #expect(rows.map(\.access) == [.member])
    }

    /// The server upgrades the guest in place, keeping its token, and the gateway in front of it answers the upgrade's
    /// `/register` 504 (a proxy that gave up waiting while the server finished): the outcome is unknown, not "not done",
    /// so the journal row is kept and the recovery's `whoami` finds the account full and finishes the upgrade. Before,
    /// the 504 deleted the row and the attempt failed, while the server held a full account the store still called a
    /// guest.
    @Test
    func aGatewayErrorOnTheUpgradesRegisterKeepsTheJournalAndTheRecoveryFinishesIt() async throws {
        // Arrange
        let world = try await GuestWorld.make(role: .app, versions: ["v1.1", "v1.2", "v1.19"], upgrade: .inPlace(.keptAnswerHeld))
        let launch = try await world.launch()
        let register = RequestPattern(.post, GuestUpgradeTests.register)

        // Act
        async let attempt = launch.upgrade(answering: .registrationToken("model-registration-token"))
        let arrival = await world.server.awaitRequest(register, count: 2)
        let lost = world.server.answer(register, with: .json(status: 504, [:]))
        if lost == nil {
            world.server.shutDown()
        }
        let outcome = await attempt
        let reading = try await launch.upgradeReading()
        let rows = try await world.unit.registry.accounts()
        await launch.quit()
        world.server.shutDown()

        // Assert
        guard case .arrived = arrival, lost != nil else {
            Issue.record("the upgrade's stage answer never reached the server, or was not held there: \(arrival)")
            return
        }
        #expect(world.model.current(world.guest)?.kind == .full)
        #expect(outcome == .upgraded)
        #expect(rows.map(\.key) == [world.key])
        #expect(rows.map(\.access) == [.member])
        #expect(reading.journal == .none)
    }

    /// `POST /register`.
    static let register = "/_matrix/client/v3/register"
    /// `GET /sync`.
    static let sync = "/_matrix/client/v3/sync"
    /// `credentials.access` of a member.
    static let memberCode: Int64 = 1
    /// `credentials.access` of a guest.
    static let guestCode: Int64 = 2
    /// `identity_binding.gate_basis` confirmed by the server's rollback marker.
    static let serverMarker: Int64 = 1
    /// `identity_binding.gate_basis` confirmed by local evidence.
    static let localEvidence: Int64 = 2
}

/// An upgrade attempt that leaves the guest a guest.
enum UnchangedUpgrade: CaseIterable, Sendable, CustomTestStringConvertible {
    /// `whoami` with the guest's token answers without `is_guest`.
    case whoamiNotAGuest
    /// The login flows prefer OAuth (`oauth_aware_preferred` on `m.login.sso`).
    case oauthPreferred
    /// Refused before any stage with 403 `M_GUEST_ACCESS_FORBIDDEN`.
    case guestAccessForbidden
    /// Refused before any stage with 403 `M_FORBIDDEN`.
    case forbidden
    /// The answer names the guest's own session and `whoami` still says guest.
    case stillGuest
    /// The user cancels the registration-token stage.
    case cancelled

    /// How the model answers the upgrade's `/register`.
    var serverUpgrade: FabricTestServer.GuestUpgrade {
        switch self {
        case .whoamiNotAGuest, .oauthPreferred, .cancelled: .anotherUser
        case .guestAccessForbidden: .refused(errcode: "M_GUEST_ACCESS_FORBIDDEN")
        case .forbidden: .refused(errcode: "M_FORBIDDEN")
        case .stillGuest: .stillGuest
        }
    }

    /// What the test scripts besides the model's rule, once the guest is owned.
    func script(_ world: GuestWorld) {
        switch self {
        case .whoamiNotAGuest:
            world.server.enqueue(
                .response(.ok(["user_id": .string(world.guest.userId.rawValue), "device_id": .string(world.guest.deviceId.rawValue)])),
                for: RequestPattern(.get, "/_matrix/client/v3/account/whoami"))
        case .oauthPreferred:
            world.answerLoginFlows([["type": "m.login.sso", "oauth_aware_preferred": true]])
        case .guestAccessForbidden, .forbidden, .stillGuest, .cancelled:
            break
        }
    }

    /// The answer to every stage.
    var stageAnswer: UIAAnswer {
        switch self {
        case .cancelled: .cancel
        case .whoamiNotAGuest, .oauthPreferred, .guestAccessForbidden, .forbidden, .stillGuest: .registrationToken("model-registration-token")
        }
    }

    /// The outcome.
    var expectedOutcome: GuestUpgradeOutcome {
        switch self {
        case .whoamiNotAGuest, .oauthPreferred, .guestAccessForbidden, .forbidden: .notOffered
        case .stillGuest: .notUpgraded
        case .cancelled: .failed(.interactiveAuthentication(.cancelledByUser))
        }
    }

    /// The `/register` requests the attempt sends: none before the server is known to upgrade guests the legacy way,
    /// one refused before any stage, two for a stage answered or cancelled after the first.
    var expectedRegisters: Int {
        switch self {
        case .whoamiNotAGuest, .oauthPreferred: 0
        case .guestAccessForbidden, .forbidden, .cancelled: 1
        case .stillGuest: 2
        }
    }

    /// The case's name in the test report.
    var testDescription: String {
        "\(self)"
    }
}
