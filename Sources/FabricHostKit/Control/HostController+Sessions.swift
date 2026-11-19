internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricRuntime
internal import FabricStore
internal import FabricPresentation
internal import FabricWork
internal import Foundation

/// The session lines (owner): Settings › Accounts' sessions through the production `DeviceSessions` (ES 1.8.11, EI 1.12),
/// the component the window's sessions pane uses, over the owner's `OwnerOperations`.
///
/// | Command | Arguments | Effect |
/// |---|---|---|
/// | `sessions` | `account` | `{"sessions": [{"device", "current", "old", "serverListsIt"}]}`: the list the pane shows |
/// | `signOutSessions` | `account`, `devices`, `password` | the pane's sign-out of `devices`, its password stage answered with `password` once; a password the server refuses ends it cancelled |
/// | `answerOldSessions` | `account`, `answer` (`removed`, `declined`) | the answer to the old-sessions offer (`edge.deviceManagement`) |
/// | `renameSession` | `account`, `device`, `name` | the pane's rename of `device` (`account.renameDevice`), answered with its outcome |
extension HostController {
    /// The account's sessions as the pane lists them.
    func sessions(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let sessions = try await deviceSessions(of: try arguments.required(AccountKey.self, "account", of: "sessions"), password: nil)
        switch await sessions.list() {
        case .listed(let listed):
            let entries: [JSONValue] = listed.map { session in
                let old: Bool
                let listedByServer: Bool
                switch session.origin {
                case .listed:
                    old = false
                    listedByServer = true
                case .oldSessionOfThisMac(let serverListsIt):
                    old = true
                    listedByServer = serverListsIt
                }
                return [
                    "device": .string(session.id.rawValue), "current": .bool(session.isCurrent), "old": .bool(old),
                    "serverListsIt": .bool(listedByServer),
                ]
            }
            return ["sessions": .array(entries)]
        case .failed(let notice):
            throw .hostFailure("the sessions could not be listed: \(notice)")
        }
    }

    /// Signs the named devices out as the pane does, answering the password stage.
    func signOutSessions(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "signOutSessions")
        let password = try arguments.required(String.self, "password", of: "signOutSessions")
        let devices = try arguments.required([DeviceId].self, "devices", of: "signOutSessions")
        let sessions = try await deviceSessions(of: account, password: password)
        let outcome = await sessions.signOut(devices, responder: SignOutPasswordResponder(password: Passphrase(password)))
        return ["outcome": .string(String(describing: outcome))]
    }

    /// Records the answer to the old-sessions offer as the pane does.
    func answerOldSessions(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "answerOldSessions")
        let answer: OldSessionsAnswer
        switch try arguments.required(String.self, "answer", of: "answerOldSessions") {
        case "removed": answer = .removed
        case "declined": answer = .declined
        default: throw .badRequest("answerOldSessions answer is removed or declined")
        }
        let outcome = await (try await deviceSessions(of: account, password: nil)).answerOldSessions(answer)
        return ["outcome": .string(String(describing: outcome))]
    }

    /// Renames `device` as the pane does; answers the outcome's description.
    func renameSession(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "renameSession")
        let device = try arguments.required(DeviceId.self, "device", of: "renameSession")
        let name = try arguments.required(String.self, "name", of: "renameSession")
        let outcome = await (try await deviceSessions(of: account, password: nil)).rename(device, to: name)
        return ["outcome": .string(String(describing: outcome))]
    }

    /// The production `DeviceSessions` of `account`, over the owner this host runs for it.
    private func deviceSessions(of account: AccountKey, password: String?) async throws(ControlFailure) -> DeviceSessions {
        guard let owned = await runtime.coordinator.runtime(of: account) else {
            throw .hostFailure("this host does not own the account")
        }
        let lookup: RegistryLookup
        do throws(RegistryFailure) {
            lookup = try await environment.registry.account(account)
        } catch {
            throw .hostFailure("the registry could not be read: \(error)")
        }
        guard case .found(let registered) = lookup else {
            throw .hostFailure("the account is not in the registry")
        }
        let environment = environment.runtime
        let own = OwnDevice(user: registered.userId, device: registered.deviceId, account: account)
        let owner = OwnerAccess(account: account, coordinator: runtime.coordinator, attention: environment.attention, time: environment.time, feed: owned.feed)
        let operations = OwnerOperations(
            owner: owner, readers: owned.readers, feed: owned.feed,
            context: UIAContext(homeserver: registered.homeserver, user: .user(registered.userId.rawValue)), opener: NoBrowser())
        let offer = OldSessionsOffer(own: own, registry: environment.registry, paths: environment.paths, homeserver: registered.homeserver, readers: owned.readers)
        let facts = StoredPolicyFacts(readers: owned.readers, access: registered.access)
        let reads = AccountReads(
            context: OperationContext(
                sender: environment.network.sender, account: account, user: registered.userId, homeserver: registered.homeserver, facts: facts))
        return DeviceSessions(
            device: own, sender: environment.network.sender, operations: operations, offer: offer, commands: owned.submitter, restrictions: owner,
            permissions: ServerAccountPermissions(stored: facts, sender: environment.network.sender, scope: .account(account)), reads: reads,
            readers: owned.readers)
    }
}

/// The user's answers to a sign-out's interactive authentication: the line's password for a password stage the server
/// has not refused. The line has one password and no user to type another, so a password stage asked again after the
/// server rejected the attempt (`previousAttempt`, a wrong password's `M_FORBIDDEN`) is cancelled: answering it with
/// the same password would only be rejected again, and `OwnerOperations` asks every challenge the intent parks with,
/// so the sign-out would resubmit without end.
struct SignOutPasswordResponder: UIAResponder {
    /// The password.
    let password: Passphrase

    /// The password for a password stage not yet refused; a refused one and anything else are cancelled.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        guard case .collectPassword = request.step, case .none = request.previousAttempt else {
            return .cancel
        }
        return .password(password)
    }
}

/// The host's browser: a headless process opens no page, and its responder cancels a browser step before one would
/// open.
nonisolated private struct NoBrowser: BrowserPageOpener {
    /// Opens nothing.
    func open(_ url: URL) async {}
}
