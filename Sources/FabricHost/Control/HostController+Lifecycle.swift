internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import FabricNotify
internal import FabricRuntime
internal import FabricStore

/// The control lines that stand for the user's choices about an account's life and its notifications: signing out
/// (`logout`), the notification settings (`notificationSettings`) and a failing notification center
/// (`presenterFailure`).
///
/// ```
/// {"cmd": "logout", "args": {"account": "…"}}
/// {"cmd": "notificationSettings", "args": {"account": "…", "deviceDelivery": "off"}}
/// {"cmd": "notificationSettings", "args": {"backgroundDelivery": "off"}}
/// {"cmd": "presenterFailure", "args": {"adds": "unavailable"}}
/// ```
extension HostController {
    /// The user confirms "Sign out" (EI 1.8, 1.11): the account enters the logout journal at `stoppingOwners`, whose
    /// `accountsChanged` makes every owner yield and every host's journal drive the wipe. Only the app's confirmation
    /// dialog enters the journal, so the line writes the registry through a handle opened as the app's writer whatever
    /// the host's role, as `provision` does for sign-in; the host's own journal and the other hosts' run the steps.
    /// Answers the row's stage.
    func logout(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "logout")
        let registry: AccountRegistry
        do throws(RegistryFailure) {
            registry = try await AccountRegistry.open(environment.paths, writer: .app, profile: ConnectionProfile(.host), signals: environment.signals)
        } catch {
            throw .hostFailure("the registry could not be opened as the app's writer: \(error)")
        }
        let shared = environment.runtime
        let custody = StoreCustody(custodian: shared.custodian, host: shared.host, bindings: shared.bindings, root: shared.paths)
        let confirmation = RegistryJournalRunner(
            parts: JournalParts(
                registry: registry, logouts: environment.logouts, custodian: shared.custodian,
                planner: StoreServerLogoutPlanner(custody: custody, custodian: shared.custodian, paths: shared.paths, profile: ConnectionProfile(.host)),
                leases: runtime.coordinator, notifications: NotificationWipeAdapter(wipe: NotificationWipe(presenter: shared.presenter)),
                sender: shared.network.sender, signals: environment.signals, paths: shared.paths, time: shared.time, jitter: .random))
        let row: RegisteredAccount
        do throws(LogoutStartFailure) {
            row = try await confirmation.beginLogout(account, consent: DestructiveConsent(confirming: .account(account)))
        } catch {
            throw .hostFailure("the logout could not start: \(error)")
        }
        return ["stage": .string(String(describing: row.stage))]
    }

    /// Changes one notification setting (PN 1.12): `deviceDelivery` ("Notifications on this Mac", `on` or `off`) is the
    /// account's local `notify_prefs` row, written by the owner and never a push rule, so this host must own the
    /// account; `backgroundDelivery` (`on` or `off`) is the device-wide preference in `registry.sqlite`, which only the
    /// app writes (every write posts `agentStatusChanged`, PN 1.2.3).
    func notificationSettings(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        switch try SettingsChange(arguments) {
        case .deviceDelivery(let account, let delivery):
            let owner = try await owned(account, for: "notificationSettings deviceDelivery")
            do throws(StoreFailure) {
                _ = try await owner.writer.write(.commandImport(TraceID.random()), context: commitContext) { txn throws(StoreFailure) in
                    try LedgerPreferences.setDeviceDelivery(delivery, in: &txn)
                }
            } catch {
                throw .hostFailure("the notification preference could not be written: \(error)")
            }
        case .backgroundDelivery(let preference):
            guard case .app = environment.options.role else {
                throw .hostFailure("only the app writes the background-delivery preference")
            }
            do throws(StoreFailure) {
                try await environment.preferences.setBackgroundDelivery(preference)
            } catch {
                throw .hostFailure("the background-delivery preference could not be written: \(error)")
            }
        case .agentAccess(let preference):
            guard case .app = environment.options.role else {
                throw .hostFailure("only the app writes the agent access preference")
            }
            do throws(StoreFailure) {
                try await environment.preferences.setAgentAccess(preference)
            } catch {
                throw .hostFailure("the agent access preference could not be written: \(error)")
            }
        }
        return [:]
    }

    /// Test-only (agent access 17.3): replaces the accounts agent work demands with `accounts`, which an agent host
    /// serving on demand then owns, silently, as `AccessDemand` makes the agent do; an empty list ends every demand
    /// (each account lingers 120 s of the host's clock).
    func setAccessDemand(_ arguments: JSONView) throws(ControlFailure) -> JSONValue {
        guard case .agent = environment.options.role else {
            throw .hostFailure("setAccessDemand drives an agent host's standing")
        }
        demand.set(Set(try arguments.required([AccountKey].self, "accounts", of: "setAccessDemand")))
        return [:]
    }

    /// Makes this host's notification center fail every later add (`unavailable` or `refused`) until `none` clears it.
    func presenterFailure(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let text = try arguments.required(String.self, "adds", of: "presenterFailure")
        guard let failure = PresenterAddFailure(name: text) else {
            throw .badRequest("presenterFailure adds is none, unavailable or refused")
        }
        await environment.reportedPresenter.failAdds(failure)
        return [:]
    }

    /// The runtime of `account` this host owns, or a host failure naming `command`: the lines that write an account's
    /// store run in its owner, as the app's own actions do while it owns every account.
    func owned(_ account: AccountKey, for command: String) async throws(ControlFailure) -> AccountRuntime {
        guard let owner = await runtime.coordinator.runtime(of: account) else {
            throw .hostFailure("\(command) needs this host to own the account")
        }
        return owner
    }

    /// The commit context of a line's write: the attention facts this host published, at this instant of the host's
    /// continuous clock (backbone 3.7, CR-W6-4).
    var commitContext: CommitContext {
        environment.attention.context(receivedAt: environment.time.source.continuousNow)
    }
}

/// The one change a `notificationSettings` line makes.
private enum SettingsChange {
    /// "Notifications on this Mac" of an account.
    case deviceDelivery(AccountKey, DeviceDelivery)
    /// Background delivery on this Mac.
    case backgroundDelivery(BackgroundDeliveryPreference)
    /// Agent access on this Mac (agent access 2.3).
    case agentAccess(AgentAccessPreference)

    /// The change of `arguments`: exactly one of `deviceDelivery` (with `account`), `backgroundDelivery` and `agentAccess`.
    init(_ arguments: JSONView) throws(ControlFailure) {
        let device = try arguments.optional(String.self, "deviceDelivery", of: "notificationSettings")
        let background = try arguments.optional(String.self, "backgroundDelivery", of: "notificationSettings")
        let access = try arguments.optional(String.self, "agentAccess", of: "notificationSettings")
        switch (device, background, access) {
        case (.some(let text), .none, .none):
            self = .deviceDelivery(
                try arguments.required(AccountKey.self, "account", of: "notificationSettings"), try Self.switched(text, on: .on, off: .off))
        case (.none, .some(let text), .none):
            self = .backgroundDelivery(try Self.switched(text, on: .on, off: .off))
        case (.none, .none, .some(let text)):
            self = .agentAccess(try Self.switched(text, on: .on, off: .off))
        default:
            throw .badRequest("notificationSettings changes exactly one of deviceDelivery, backgroundDelivery and agentAccess")
        }
    }

    /// The value of an `on` or `off` text.
    private static func switched<Value>(_ text: String, on: Value, off: Value) throws(ControlFailure) -> Value {
        switch text {
        case "on": on
        case "off": off
        default: throw .badRequest("notificationSettings values are on or off")
        }
    }
}
