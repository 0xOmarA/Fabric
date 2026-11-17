internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import FabricRuntime
internal import FabricStore
internal import Foundation

/// Carries out the host's control lines (PN 4.4) against its runtime and environment, and answers each one.
///
/// | Command | Arguments | Effect |
/// |---|---|---|
/// | `status` | | role, pid, each registered account's ownership state, and the locale the host runs in (`languages`, and 1234.5 as Foundation writes it, `number`; `HostLocale`) |
/// | `provision` | `user`, `device`, `accessToken`, `homeserver`, `refreshToken`, `expiresInMilliseconds`, `issuedAt` | signs a device in as an account of the root |
/// | `submit` | `account` and one of `send`, `createRoom`, `raw` | writes a command to the account's inbox |
/// | `probe` | `account`, `probe`, `room` | reads the account's store (`HostProbes`) |
/// | `respond` | `identifier`, `category`, `action`, `text`, `activation` | a notification response, through the router |
/// | `attention` | `window`, `session`, `lastInputMilliseconds`, `timeline` | publishes attention facts (instants are offsets from now) |
/// | `idle` | `seconds`, `growWithClock` | the system-wide input idle time |
/// | `advanceClock` | `milliseconds`, `asleep` | moves the manual clocks (awake time, or machine sleep) and answers once the host is quiescent, with the clock reading (`HostQuiescence.reading`) |
/// | `clock` | | the clock reading, without moving anything |
/// | `settle` | `untilExchanges` | answers once the host is quiescent (with exactly `untilExchanges` exchanges on the wire), with the clock reading |
/// | `signal` | `signal`, `account` | delivers a signal another host posted (`--signals relay`) |
/// | `census` | | the host's resource census: every count by measure, and every meter's peak |
/// | `reconciler` | `account` | whether the owner's reconciler has nothing to do until a new trigger, and when its timed pass falls (owner) |
/// | `sleep`, `wake`, `displaysAsleep`, `displaysAwake`, `lock`, `unlock`, `path` | | an operating-system event |
/// | `setAuthorization` | `value` | the shared permission |
/// | `dismiss` | `identifier` | the user removes a delivered notification |
/// | `crashAt`, `disarm` | `rule`, `name` | arms or disarms crash points in this process |
/// | `keychain` | `state` | locks, unlocks or holds (`awaitingUser`: reads wait) this host's view of the shared keychain |
/// | `sessions`, `signOutSessions`, `answerOldSessions`, `renameSession` | `account` (and `devices`, `password`, `answer`, `device`, `name`) | Settings › Accounts' sessions through the production `DeviceSessions` (owner) |
/// | `preview`, `directory`, `resolveAlias`, `profile`, `searchMessages`, `jump`, `joinSuccessor`, `exportKeys`, `importKeys` | see `HostController+Window` | the window's reads and actions through the components its panes use |
/// | `signIn` | `homeserver`, `user`, `password` | the user's password sign-in through the production sign-in model (`SignInComposition`), answered with the created account |
/// | `yield` | `account` | asks this host's owner of the account to yield, as a `yieldRequested` does |
/// | `leases` | | the lease census: every watched lease, whether it ended and which owner components of it are alive |
/// | `quit` | | yields every account and exits once every lease ended |
/// | `start` | | starts a runtime held by `--runtime held` |
/// | `logout` | `account` | the user confirms "Sign out": the account enters the logout journal |
/// | `notificationSettings` | `account` and `deviceDelivery`, or `backgroundDelivery`, or `agentAccess` | "Notifications on this Mac" (owner), or background delivery or agent access (app) |
/// | `receiptSwitch` | `account`, `room`, `send` (`true`, `false` or `null`) | a conversation's Send Read Receipts switch in its details (DESIGN.md 3.13.2), which the gate's receipts read through the app's rule; `null` is never turned |
/// | `approveAgentClient`, `denyAgentClient`, `setAgentClientScope`, `setAgentGrantOptions`, `revokeAgentClient`, `reviewAgentClient`, `clearAgentActivity`, `setAgentAccess`, `answerAgentStep`, `editAgentRequest`, `deleteGrantAnchor`, `writeGrantAnchor` | see `HostController+AgentAccess` | Settings > Agents through `AccessGrantWriter` (app), and `agent.sqlite` and the anchor item as another process changes them (agent access 17.3) |
/// | `answerParkedIntent`, `answerUIA`, `answerNeedsUser`, `writeAccountData`, `swapStepBodies` | see `HostController+AgentAccessAnswers` | what waits for the user, through the writers the sheets call, and account data through the engine's writer (agent access 17.3) |
/// | `presenterFailure` | `adds` | this host's notification center fails every later add (`unavailable`, `refused`) or none |
/// | `identity` | `account`, `operation`, `password` | an identity operation of EI 1.28, answered when it ended (owner) |
/// | `repair` | `account`, `room` | the user's "Repair room" (DC's `sync.repairRoom` command) |
/// | `paginate` | `account`, `room`, `pages`, `visibleItems` | scrolls into the room's newest gap of main (owner) |
/// | `prune` | `account`, `retainedDecisions`, `retainedCommits` | runs `notify.prune` at lowered retention until drained (owner) |
///
/// Lines marked "owner" write the account's store and need this host to own the account, as the app does while it
/// runs; the others work in any host. `advanceClock`, `clock` and `settle` need `--clock manual`, `signal` needs
/// `--signals relay`. Every answer states the coordinator's exchanges on the wire as `exchangesInFlight`.
struct HostController: Sendable {
    /// The environment.
    let environment: HostEnvironment
    /// The runtime.
    let runtime: ProcessRuntime
    /// The process's accounts, whoever owns them: what the agent-access lines read grants and rooms through.
    let access: ProcessAccess
    /// Where answers and events go.
    let output: HostOutput
    /// The role's main-actor parts: the response router and, in the app, the receipt gate.
    let surface: HostSurface
    /// Asks the host to quit.
    let quit: @Sendable () async -> Void
    /// Starts a held runtime.
    let start: @Sendable () -> Void
    /// The accounts agent access's `AccessDemand` publishes (`HostDemandSink`), which an agent host's standing owns on
    /// demand and the `accessDemand` probe reads (agent access 2.4, 17.3).
    let demand: HostDemand
    /// The agent host's standing, whose last plan the `servingPlan` probe reads; absent in an app host.
    let standing: HostStanding?
    /// The host's agent-access server once composed, which `accessWork`, `bridgeTransfers` and `answerNeedsUser` read.
    let serving: HostAccessServing

    /// Handles one line: parses it, carries it out, writes its answer.
    func handle(line: String) async {
        await reply(to: line)()
    }

    /// Parses `line` and carries it out; returns the writing of its answer, which the control loop calls once it
    /// stopped counting the line (`ControlLoop`). The answer is made here, so what it states (`exchangesInFlight`
    /// included) is what the line saw.
    func reply(to line: String) async -> @Sendable () -> Void {
        let output = output
        let request: ControlRequest
        do {
            request = try ControlRequest.parse(line)
        } catch {
            let (id, failure, exchanges) = (error.id, error.failure, environment.exchanges.current)
            return { output.failure(id, failure, exchangesInFlight: exchanges) }
        }
        do {
            let result = try await carryOut(request)
            let exchanges = environment.exchanges.current
            return { output.answer(request.id, result, exchangesInFlight: exchanges) }
        } catch {
            let exchanges = environment.exchanges.current
            return { output.failure(request.id, error, exchangesInFlight: exchanges) }
        }
    }

    /// Carries out `request` and returns its result.
    private func carryOut(_ request: ControlRequest) async throws(ControlFailure) -> JSONValue {
        let arguments = request.arguments
        switch request.command {
        case "status": return await status()
        case "provision": return try await provision(arguments)
        case "submit": return try await submit(arguments)
        case "compose": return try await compose(arguments)
        case "probe": return try await probe(arguments)
        case "respond": return try await respond(arguments)
        case "attention": return try await attention(arguments)
        case "idle": return try idle(arguments)
        case "advanceClock": return try await advanceClock(arguments)
        case "clock": return try clock()
        case "settle": return try await settle(arguments)
        case "signal": return try signal(arguments)
        case "census": return census()
        case "reconciler": return try await reconciler(arguments)
        case "sleep": return deliver(.willSleep)
        case "wake": return deliver(.didWake)
        case "displaysAsleep": return deliver(.displaysAsleep)
        case "displaysAwake": return deliver(.displaysAwake)
        case "lock": return deliver(.sessionInactive)
        case "unlock": return deliver(.sessionActive)
        case "path": return try path(arguments)
        case "setAuthorization": return try setAuthorization(arguments)
        case "dismiss": return try dismiss(arguments)
        case "crashAt": return try crashAt(arguments)
        case "disarm": return try disarm(arguments)
        case "keychain": return try keychain(arguments)
        case "signIn": return try await signIn(arguments)
        case "guestSignIn": return try await guestSignIn(arguments)
        case "upgradeGuest": return try await upgradeGuest(arguments)
        case "finishGuestUpgrade": return try await finishGuestUpgrade(arguments)
        case "removeAccount": return try await removeAccount(arguments)
        case "sessions": return try await sessions(arguments)
        case "signOutSessions": return try await signOutSessions(arguments)
        case "answerOldSessions": return try await answerOldSessions(arguments)
        case "yield": return try await yield(arguments)
        case "leases": return leases()
        case "footprint": return try footprint()
        case "quit":
            await quit()
            return [:]
        case "start":
            start()
            return [:]
        case "logout": return try await logout(arguments)
        case "notificationSettings": return try await notificationSettings(arguments)
        case "presenterFailure": return try await presenterFailure(arguments)
        case "identity": return try await identity(arguments)
        case "repair": return try await repair(arguments)
        case "paginate": return try await paginate(arguments)
        case "prune": return try await prune(arguments)
        case "evict": return try await evict(arguments)
        case "storageSettings": return try await storageSettings(arguments)
        case "renameSession": return try await renameSession(arguments)
        case "preview": return try await preview(arguments)
        case "directory": return try await directory(arguments)
        case "resolveAlias": return try await resolveAlias(arguments)
        case "profile": return try await profile(arguments)
        case "searchMessages": return try await searchMessages(arguments)
        case "jump": return try await jump(arguments)
        case "joinSuccessor": return try await joinSuccessor(arguments)
        case "exportKeys": return try await exportKeys(arguments)
        case "importKeys": return try await importKeys(arguments)
        case "logCanary": return try logCanary(arguments)
        case "receiptSwitch": return try receiptSwitch(arguments)
        default:
            guard let answer = try await agentAccessLine(request.command, arguments) else {
                throw .unknownCommand(request.command)
            }
            return answer
        }
    }

    /// The host's role, pid, every registered account's ownership state and the locale it runs in.
    private func status() async -> JSONValue {
        let rows = (try? await environment.registry.accounts()) ?? []
        var accounts: [JSONValue] = []
        for row in rows {
            var described = HostReporter.describe(account: row.key, state: await runtime.coordinator.state(of: row.key))
            described["stage"] = .string(String(describing: row.stage))
            accounts.append(.object(described))
        }
        let locale = HostLocale.effect()
        return [
            "role": .string(environment.options.role.name), "pid": .number(JSONNumber(Int64(environment.platform.process.pid))),
            "accounts": .array(accounts), "languages": .array(locale.languages.map(JSONValue.string)), "number": .string(locale.number),
        ]
    }

    /// Arms the crash-point rules of `rule` (the `FABRIC_CRASH_POINTS` format) in this process; a release build has no
    /// arming, so it refuses the request.
    private func crashAt(_ arguments: JSONView) throws(ControlFailure) -> JSONValue {
        let text = try arguments.required(String.self, "rule", of: "crashAt")
        let rules: [CrashPointRule]
        do {
            rules = try CrashPoints.parse(text)
        } catch {
            throw .badRequest("crashAt has a malformed rule: \(text)")
        }
        #if DEBUG
            for rule in rules {
                CrashPoints.arm(rule)
            }
            return ["armed": .number(JSONNumber(rules.count))]
        #else
            throw .badRequest("crashAt needs a debug build: a release build has no crash-point arming (\(rules.count) rules refused)")
        #endif
    }

    /// Disarms every crash-point rule named `name`; a release build has no arming, so it refuses the request.
    private func disarm(_ arguments: JSONView) throws(ControlFailure) -> JSONValue {
        let name = try arguments.required(String.self, "name", of: "disarm")
        #if DEBUG
            CrashPoints.disarm(name: name)
            return [:]
        #else
            throw .badRequest("disarm needs a debug build: a release build has no crash-point arming (\(name))")
        #endif
    }

    /// Asks this host's owner of `account` to yield, as the agent does on `yieldRequested`.
    private func yield(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "yield")
        await runtime.coordinator.yield(account, reason: .requested)
        return [:]
    }

    /// The lease census (PN 1.15, MP14): `{"leases": [{"account", "generation", "state", "alive"}]}`, `state` being
    /// `current` or `ended` and `alive` the names of the lease's owner components still allocated, so a system test
    /// checks after a handover that nothing of the previous owner's lease is left.
    private func leases() -> JSONValue {
        let leases: [JSONValue] = runtime.environment.census.snapshot().map { lease in
            let state: String =
                switch lease.standing {
                case .current: "current"
                case .ended: "ended"
                }
            return [
                "account": .string(lease.account.rawValue), "generation": .number(JSONNumber(lease.generation.value)), "state": .string(state),
                "alive": .array(lease.alive.map { .string($0) }),
            ]
        }
        return ["leases": .array(leases)]
    }
}
