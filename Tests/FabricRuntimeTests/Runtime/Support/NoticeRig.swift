import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestTime

/// The agent's health notices over a real registry, `agent.sqlite` and `app.lock` (PN 1.10.3): one signed-in
/// account, the unit's health board, a `NoticeCenter` as the bundle's presenter, and a noticer over them, every clock
/// of them one manual source the test drives.
struct NoticeRig: Sendable {
    /// The clocks and tracked activity of the unit and the noticer.
    let time: ManualTimeSource
    /// The runtime unit (registry, board, permission monitor, data root).
    let unit: RuntimeUnit
    /// The presenter.
    let center: NoticeCenter
    /// `agent.sqlite`.
    let store: AgentStatusStore
    /// The noticer under test.
    let noticer: HealthNoticer
    /// The signed-in account.
    let account: RegisteredAccount

    /// A rig with one active account and no problem reported.
    static func make() async throws -> NoticeRig {
        let time = ManualTimeSource()
        let center = NoticeCenter()
        let unit = try await RuntimeUnit.make(role: .agent, presenting: .given(center), time: time.timeSource)
        let account = try await unit.signIn()
        let store = try await AgentStatusStore.open(unit.paths, profile: .host)
        return NoticeRig(
            time: time, unit: unit, center: center, store: store, noticer: noticer(unit: unit, center: center, store: store), account: account)
    }

    /// A noticer of `unit` recording into `store`.
    static func noticer(unit: RuntimeUnit, center: NoticeCenter, store: AgentStatusStore) -> HealthNoticer {
        HealthNoticer(
            notices: HealthNotices(
                presenter: center, records: store, renderer: unit.environment.renderer, authorization: unit.environment.authorization),
            inputs: HealthNoticerInputs(environment: unit.environment))
    }

    /// A second agent over the same center and registry whose `agent.sqlite` is new and empty, as after the file was
    /// found damaged and recreated.
    func recreatedAgent() async throws -> HealthNoticer {
        let fresh = try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: "recreated")), profile: .host)
        return Self.noticer(unit: unit, center: center, store: fresh)
    }

    /// A second agent process over the same center and registry: its own health board `board`, on which nothing is
    /// reported yet, and a new, empty `agent.sqlite`, as after the file was found damaged and recreated.
    func restartedAgent(board: HealthBoard) async throws -> RestartedAgent {
        let fresh = try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: "restarted")), profile: .host)
        let environment = unit.environment
        let noticer = HealthNoticer(
            notices: HealthNotices(presenter: center, records: fresh, renderer: environment.renderer, authorization: environment.authorization),
            inputs: HealthNoticerInputs(board: board, registry: environment.registry, paths: unit.paths, time: environment.time))
        return RestartedAgent(noticer: noticer, store: fresh)
    }

    /// Takes `app.lock` as a UI role does (it is free, so at once).
    func launchApp() async throws -> HeldRoleLock {
        guard case .acquired(let app) = await RoleLock.acquireApp(unit.paths, retryFor: .zero, time: time.timeSource) else {
            throw NoticeRigFailure.appLockHeld
        }
        return app
    }

    /// Reports `problem` for the account from `source`.
    func report(_ problem: DeliveryProblem, from source: HealthSource) async {
        await unit.environment.board.report(.problem(problem), from: source, account: account.key)
    }

    /// Clears `source`'s problem for the account.
    func clear(_ source: HealthSource) async {
        await unit.environment.board.report(.clear, from: source, account: account.key)
    }

    /// The account's notice identifier.
    var identifier: NotificationIdentifier {
        get throws {
            try NotificationIdentifier.health(.account(account.key))
        }
    }

    /// The record of the account's notice saying `problem` in `state`.
    func record(_ problem: String, _ state: HealthNoticeState) throws -> HealthNoticeRecord {
        HealthNoticeRecord(scope: .account(account.key), problem: try HealthProblemCode(problem), state: state)
    }

    /// The marker of the account's notice saying `problem`.
    func marker(_ problem: String) throws -> NotificationMarker {
        .healthNotice(HealthNoticeTag(scope: .account(account.key), problem: try HealthProblemCode(problem)))
    }
}

/// The noticer of a restarted agent and its `agent.sqlite`.
struct RestartedAgent: Sendable {
    /// The noticer.
    let noticer: HealthNoticer
    /// Its `agent.sqlite`.
    let store: AgentStatusStore
}

/// Why a notice rig could not do what a test asked.
enum NoticeRigFailure: Error {
    /// `app.lock` was held by something else.
    case appLockHeld
}
