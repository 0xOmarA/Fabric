internal import FabricAccount
internal import FabricAgentAccess
internal import FabricCore
internal import FabricJSON
internal import FabricPlatform
internal import FabricRuntime
internal import FabricStore
internal import FabricWork
internal import Foundation

/// The agent-access control lines of agent access 17.3 that W12.7e owns, the app's side of Settings > Agents (4.3, 4.4,
/// 11): each calls the writer the sheets call (PN 4.4's rule), `AccessGrantWriter` over the app's registry module with
/// the Keychain anchor writer, so a test approves, narrows and revokes exactly as the user does. They need an app host,
/// as only the app writes grants (CR-W12-51). `deleteGrantAnchor` and `writeGrantAnchor` change the anchor item through
/// the test Keychain directly, as another process would (AA-S4), never through the writer.
///
/// | Command | Arguments | Effect |
/// |---|---|---|
/// | `approveAgentClient` | `client`, `scope`, `accounts`, `options`, `consented` | Allow on the client's verified request: the named accounts (default every account its MAC verifies on) at `scope` with `options`, consenting to the `consented` classes (default every class `scope` admits) |
/// | `denyAgentClient` | `client` | Don't Allow on the client's request |
/// | `setAgentClientScope` | `client`, `scope`, `accounts` | the approved client's scope, on the named accounts (default the ones it holds), keeping each grant's options |
/// | `setAgentGrantOptions` | `client`, `account`, `options` | one grant's options, keeping its scope |
/// | `revokeAgentClient` | `client` | Remove: the client and every grant of it |
/// | `clearAgentActivity` | | Clear Activity: every activity row of the registered accounts up to the newest one now |
/// | `setAgentAccess` | `value` (`on`, `off`) | Settings > Agents' main switch |
/// | `answerAgentStep` | `step` (hex), `account`, `allow` | Allow or Don't Allow on a step's sheet through `AccessGrantWriter.answer`: recorded with its MAC while the step waits; answers `{"outcome": "recorded"|"withdrawn"|"lapsed"|"answered"}` |
/// | `editAgentRequest` | `client`, `name` | rewrites a request row's display name in `agent.sqlite` and keeps its MACs, as a file-level change would (AA-S4) |
/// | `deleteGrantAnchor` | | deletes the anchor item, as another process would |
/// | `reviewAgentClient`, `answerParkedIntent`, `answerUIA`, `answerNeedsUser`, `writeAccountData`, `swapStepBodies` | see `HostController+AgentAccessAnswers` | |
/// | `writeGrantAnchor` | `value` (hex) | replaces the anchor item's bytes, as another process would |
///
/// `client` names a client by its key's hex or by its measured display name. `options` is
/// `{"encrypted": "included"|"excluded", "newPeople"|"creating"|"joining"|"invitations"|"renaming"|"displayName"|"files":
/// "ask"|"dontAsk", "sends": "notify"|"silent", "pushes": "off"|"referencesOnly"|"withNamesAndText"}`, each member optional
/// (4.2's default when absent: every ask on). `setAgentGrantOptions` with `"form": "first"` then reseals the grant's body
/// in the options' first stored form (`new_people` and `joining` beside the other options, no `asks`), as a build before
/// the six asks left it, so a test sees what an upgraded Fabric makes of a program approved then. `consented`
/// is a list of action class names (`read`, `converse`, ...), each one `scope` admits, so a test writes a grant as an
/// older release left it, whose catalog offered fewer classes when the user approved (4.2's "No silent widening",
/// AA-G1, AA-S24; W12.7i).
extension HostController {
    /// Carries out `command` when it is one of agent access's app-side lines; `nil` for any other command.
    func agentAccessLine(_ command: String, _ arguments: JSONView) async throws(ControlFailure) -> JSONValue? {
        switch command {
        case "approveAgentClient": return try await approveAgentClient(arguments)
        case "denyAgentClient": return try await denyAgentClient(arguments)
        case "setAgentClientScope": return try await setAgentClientScope(arguments)
        case "setAgentGrantOptions": return try await setAgentGrantOptions(arguments)
        case "revokeAgentClient": return try await revokeAgentClient(arguments)
        case "clearAgentActivity": return try await clearAgentActivity()
        case "setAgentAccess": return try await setAgentAccess(arguments)
        case "answerAgentStep": return try await answerAgentStep(arguments)
        case "editAgentRequest": return try await editAgentRequest(arguments)
        case "deleteGrantAnchor": return try deleteGrantAnchor()
        case "writeGrantAnchor": return try writeGrantAnchor(arguments)
        default: return try await agentAccessAnswerLine(command, arguments)
        }
    }

    /// Allow (4.4 step 5) through `AccessGrantWriter.approve`: the request's verified accounts, or the named ones, each
    /// granted `scope` with `options`, consenting to the `consented` classes, or to every class `scope` admits when the
    /// line names none (the sheet's sentence, 4.5).
    private func approveAgentClient(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let name = try arguments.required(String.self, "client", of: "approveAgentClient")
        let scope = try Self.scope(arguments, of: "approveAgentClient")
        let options = try Self.options(arguments, of: "approveAgentClient")
        let consented = try Self.consented(arguments, at: scope, of: "approveAgentClient")
        let request = try await verifiedRequest(named: name)
        let accounts = try arguments.optional([AccountKey].self, "accounts", of: "approveAgentClient") ?? request.verifiedAccounts.sorted { $0.rawValue < $1.rawValue }
        var grants: [AccountKey: GrantBody] = [:]
        for account in accounts {
            grants[account] = GrantBody(scope: scope, options: options, consentedClasses: consented, grantedAt: grantTime(on: account))
        }
        let writer = try await grantWriter()
        do {
            try await writer.approve(request, grants: grants)
        } catch {
            throw .hostFailure("approveAgentClient could not write the grants: \(error)")
        }
        return ["client": .string(request.identity.key.hex), "accounts": .array(accounts.map { .string($0.rawValue) })]
    }

    /// Don't Allow (4.4) through `AccessGrantWriter.deny`.
    private func denyAgentClient(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let request = try await verifiedRequest(named: try arguments.required(String.self, "client", of: "denyAgentClient"))
        let writer = try await grantWriter()
        do {
            try await writer.deny(request)
        } catch {
            throw .hostFailure("denyAgentClient could not write the decision: \(error)")
        }
        return ["client": .string(request.identity.key.hex)]
    }

    /// The approved client's scope (4.6: widening or narrowing) through `AccessGrantWriter.setGrants`, on the named
    /// accounts or every account it holds, each keeping its options; its other grants are kept as they are.
    private func setAgentClientScope(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let client = try await clientRecord(named: try arguments.required(String.self, "client", of: "setAgentClientScope"))
        let scope = try Self.scope(arguments, of: "setAgentClientScope")
        var grants = try await currentGrants(of: client.identity.key)
        let accounts = try arguments.optional([AccountKey].self, "accounts", of: "setAgentClientScope") ?? Array(grants.keys)
        for account in accounts {
            let options = grants[account]?.options ?? .defaults
            grants[account] = Self.body(scope: scope, options: options, grantedAt: grantTime(on: account))
        }
        try await write(grants, of: client, line: "setAgentClientScope")
        return ["client": .string(client.identity.key.hex), "accounts": .array(grants.keys.sorted { $0.rawValue < $1.rawValue }.map { .string($0.rawValue) })]
    }

    /// One grant's options (4.2) through `AccessGrantWriter.setGrants`, keeping its scope and the client's other grants.
    private func setAgentGrantOptions(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let client = try await clientRecord(named: try arguments.required(String.self, "client", of: "setAgentGrantOptions"))
        let account = try arguments.required(AccountKey.self, "account", of: "setAgentGrantOptions")
        let options = try Self.options(arguments, of: "setAgentGrantOptions")
        var grants = try await currentGrants(of: client.identity.key)
        guard let existing = grants[account] else {
            throw .hostFailure("setAgentGrantOptions: the client holds no grant on that account")
        }
        grants[account] = GrantBody(scope: existing.scope, options: options, consentedClasses: existing.consentedClasses, grantedAt: existing.grantedAt)
        try await write(grants, of: client, line: "setAgentGrantOptions")
        if try arguments.optional(String.self, JSONKey("form"), of: "setAgentGrantOptions") == "first", let body = grants[account] {
            try await resealInFirstForm(body, client: client.identity.key, account: account)
        }
        return ["client": .string(client.identity.key.hex)]
    }

    /// Remove (4.6) through `AccessGrantWriter.remove`.
    private func revokeAgentClient(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let client = try await clientRecord(named: try arguments.required(String.self, "client", of: "revokeAgentClient"))
        let writer = try await grantWriter()
        do {
            try await writer.remove(client.identity.key)
        } catch {
            throw .hostFailure("revokeAgentClient could not remove the client: \(error)")
        }
        return ["client": .string(client.identity.key.hex)]
    }

    /// Clear Activity (11) through `AccessGrantWriter.clearActivity`: every row up to the newest one now, of this
    /// `agent.sqlite` file, for every registered account.
    private func clearAgentActivity() async throws(ControlFailure) -> JSONValue {
        let file: AgentFileID
        let newest: Int64
        do throws(StoreFailure) {
            file = try await environment.agentStore.fileID()
            newest = try await environment.agentStore.activity(after: 0, limit: Int.max).last?.seq ?? 0
        } catch {
            throw .hostFailure("clearAgentActivity could not read agent.sqlite: \(error)")
        }
        let accounts = try await registeredAccounts()
        let writer = try await grantWriter()
        do {
            try await writer.clearActivity(of: file, before: newest &+ 1, accounts: accounts)
        } catch {
            throw .hostFailure("clearAgentActivity could not write the request: \(error)")
        }
        return ["before": .number(JSONNumber(newest &+ 1))]
    }

    /// Settings > Agents' main switch (4.5): the `AgentAccessPreference` the app writes.
    private func setAgentAccess(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        guard case .app = environment.options.role else {
            throw .hostFailure("only the app writes the agent access preference")
        }
        let preference: AgentAccessPreference
        switch try arguments.required(String.self, "value", of: "setAgentAccess") {
        case "on": preference = .on
        case "off": preference = .off
        default: throw .badRequest("setAgentAccess value is on or off")
        }
        do throws(StoreFailure) {
            try await environment.preferences.setAgentAccess(preference)
        } catch {
            throw .hostFailure("the agent access preference could not be written: \(error)")
        }
        return [:]
    }

    /// Allow or Don't Allow on step `step` of `account` (4.7) through `AccessGrantWriter.record`, as the step sheet
    /// answers it.
    private func answerAgentStep(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let text = try arguments.required(String.self, "step", of: "answerAgentStep")
        guard let bytes = GrantHex.bytes(of: text), let step = try? StepID(bytes: bytes) else {
            throw .badRequest("answerAgentStep step is 16 bytes of hex")
        }
        let account = try arguments.required(AccountKey.self, "account", of: "answerAgentStep")
        let allow = try arguments.required(Bool.self, "allow", of: "answerAgentStep")
        await ensureSealingKey(of: account)
        let terms = try await storedStepTerms(step, on: account)
        let writer = try await grantWriter()
        let outcome: StepAnswerOutcome
        do throws(StoreFailure) {
            outcome = try await writer.answer(allow ? .allowed : .refused, to: terms, steps: environment.agentStore)
        } catch {
            throw .hostFailure("answerAgentStep could not record the answer: \(error)")
        }
        switch outcome {
        case .recorded: return ["outcome": "recorded"]
        case .notWaiting(let ended): return ["outcome": .string(ended.rawValue)]
        case .unknown: throw .badRequest("answerAgentStep names a step that changed while it was answered")
        }
    }

    /// The answer terms of the step `step` of `account` as `agent.sqlite` holds it now, in whatever state, which the
    /// line answers as the card answers the row it drew (4.7): the card may still show an ask the program has just
    /// withdrawn, so the line answers it too and says what became of the answer. A step no row holds is refused.
    private func storedStepTerms(_ step: StepID, on account: AccountKey) async throws(ControlFailure) -> StepAnswerTerms {
        let row: AccessStepRow?
        do throws(StoreFailure) {
            row = try await environment.agentStore.accessStep(step)
        } catch {
            throw .hostFailure("answerAgentStep could not read the steps: \(error)")
        }
        guard let row, row.account == account else {
            throw .badRequest("answerAgentStep names no step of that account")
        }
        return StepAnswerTerms(row: row)
    }

    /// Rewrites the display name of the request row of the client `client` names in `agent.sqlite`, keeping its MACs,
    /// as a change to the file by another process would (AA-S4): the app then lists the row as damaged.
    private func editAgentRequest(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let name = try arguments.required(String.self, "client", of: "editAgentRequest")
        let replacement = try arguments.required(String.self, "name", of: "editAgentRequest")
        let rows: [StoredAccessRequest]
        do throws(StoreFailure) {
            rows = try await environment.agentStore.accessRequests()
        } catch {
            throw .hostFailure("the access requests could not be read: \(error)")
        }
        guard rows.contains(where: { Self.names($0.fields.identity, name) }) else {
            throw .hostFailure("no request row of \(name)")
        }
        let edited = rows.map { row -> StoredAccessRequest in
            guard Self.names(row.fields.identity, name) else {
                return row
            }
            let identity = row.fields.identity
            let fields = AccessRequestFields(
                identity: ClientIdentity(code: identity.code, kind: identity.kind, displayName: replacement, iconPath: identity.iconPath),
                teamName: row.fields.teamName, declaredName: row.fields.declaredName, code: row.fields.code, activationHash: row.fields.activationHash)
            return StoredAccessRequest(fields: fields, macs: row.macs)
        }
        do throws(StoreFailure) {
            try await environment.agentStore.replaceAccessRequests(with: edited)
        } catch {
            throw .hostFailure("the access requests could not be written: \(error)")
        }
        return [:]
    }

    /// Deletes the anchor item through the test Keychain, as another process would (AA-S4).
    private func deleteGrantAnchor() throws(ControlFailure) -> JSONValue {
        switch environment.keychain.delete(environment.namespace.grantAnchorItem).outcome {
        case .success, .itemNotFound: return [:]
        case .duplicateItem, .unavailable: throw .hostFailure("the anchor item could not be deleted")
        }
    }

    /// Replaces the anchor item's bytes through the test Keychain, as another process would (AA-S4).
    private func writeGrantAnchor(_ arguments: JSONView) throws(ControlFailure) -> JSONValue {
        let text = try arguments.required(String.self, "value", of: "writeGrantAnchor")
        guard let bytes = GrantHex.bytes(of: text) else {
            throw .badRequest("writeGrantAnchor value is hex")
        }
        let item = environment.namespace.grantAnchorItem
        let value = SecretBytes(bytes)
        switch environment.keychain.update(item, value: value).outcome {
        case .success:
            return [:]
        case .itemNotFound:
            guard case .success = environment.keychain.add(item, value: value).outcome else {
                throw .hostFailure("the anchor item could not be added")
            }
            return [:]
        case .duplicateItem, .unavailable:
            throw .hostFailure("the anchor item could not be written")
        }
    }

    /// The agent-access probes that need no account (17.3): `agentRequests`, `agentActivity`, `accessDemand`, `accessWork`
    /// and `bridgeTransfers`; `nil` for any other probe.
    func agentAccessProbe(_ probe: HostProbe) async throws(ControlFailure) -> JSONValue? {
        switch probe {
        case .agentRequests:
            return try await agentRequests()
        case .agentActivity:
            do throws(StoreFailure) {
                return HostProbes.agentActivity(try await environment.agentStore.activity(after: 0, limit: Int.max))
            } catch {
                throw .hostFailure("the activity log could not be read: \(error)")
            }
        case .accessDemand:
            return ["accounts": .array(demand.current.map(\.rawValue).sorted().map { .string($0) })]
        case .accessWork:
            return try await accessWork()
        case .bridgeTransfers:
            guard let records = serving.transfers else {
                throw .hostFailure("agent access is not serving in this host")
            }
            return HostProbes.bridgeTransfers(records)
        case .position, .ownership, .timeline, .intents, .outgoing, .imported, .megolmSessions, .keyShares, .room, .bootstrapPlan, .deviceBootstrap,
            .events, .retiredSalvage, .pins, .heldRefusals, .verificationFlows, .secretRequests, .ownSecrets, .devices, .guest, .storage, .agentOperations,
            .agentCommands,
            .arrivalJournal, .parkedAgentWork, .servingPlan, .accessSteps:
            return nil
        }
    }

    /// The kind table this host reads agent operations with (agent access 6.3): the one its agent-access server composed
    /// while one is attached, else the one it composes, `RegistrationRelease.accessKindTable()` of the host's
    /// `--registrations`. Every reader of operations in the host takes its table from here (the `agentOperations`,
    /// `agentCommands` and `parkedAgentWork` probes and the `answerNeedsUser` line), so whatever changes the server's
    /// table changes what each of them reads (AA-G23).
    func accessKinds() throws(ControlFailure) -> RegisteredKinds {
        if let composed = serving.kinds {
            return composed
        }
        do {
            return try environment.options.registrations.accessKindTable()
        } catch {
            throw .hostFailure("agent access's kind table is invalid: \(error)")
        }
    }

    /// The probes that read agent operations through the host's kind table (17.3, 6.3), `accessKinds()`:
    /// `agentOperations` and `agentCommands`; `nil` for any other probe.
    func kindTableProbe(_ probe: HostProbe, readers: ReaderPool) async throws(ControlFailure) -> JSONValue? {
        let commands: [CommandID]?
        switch probe {
        case .agentOperations:
            commands = nil
        case .agentCommands(let named):
            commands = named
        case .position, .ownership, .timeline, .intents, .outgoing, .imported, .megolmSessions, .keyShares, .room, .bootstrapPlan, .deviceBootstrap,
            .events, .retiredSalvage, .pins, .heldRefusals, .verificationFlows, .secretRequests, .ownSecrets, .devices, .guest, .storage, .arrivalJournal,
            .parkedAgentWork, .servingPlan, .agentRequests, .agentActivity, .accessDemand, .accessWork, .bridgeTransfers, .accessSteps:
            return nil
        }
        let kinds = try accessKinds()
        do throws(StoreFailure) {
            return try await readers.read { snapshot throws(StoreFailure) in
                guard let commands else {
                    return try HostProbes.agentOperations(kinds: kinds, snapshot)
                }
                return try HostProbes.agentCommands(commands, kinds: kinds, snapshot)
            }.value
        } catch {
            throw .hostFailure("the probe failed: \(error)")
        }
    }

    /// `accessWork`: each registered account store's statements and rows, and the server's catalog and grant-set reads,
    /// since the probe's last read.
    private func accessWork() async throws(ControlFailure) -> JSONValue {
        let rows: [RegisteredAccount]
        do throws(RegistryFailure) {
            rows = try await environment.registry.accounts()
        } catch {
            throw .hostFailure("the registry could not be read: \(error)")
        }
        var stores: [AccountKey: URL] = [:]
        for row in rows {
            stores[row.key] = StoreLocation(root: environment.paths, account: row.key).paths.store
        }
        guard let work = serving.accessWork(stores: stores) else {
            throw .hostFailure("agent access is not serving in this host")
        }
        return HostProbes.accessWork(work)
    }

    /// `agentRequests`: every request row as the app lists it under the registered accounts' keys.
    private func agentRequests() async throws(ControlFailure) -> JSONValue {
        let rows: [StoredAccessRequest]
        do throws(StoreFailure) {
            rows = try await environment.agentStore.accessRequests()
        } catch {
            throw .hostFailure("the access requests could not be read: \(error)")
        }
        let keyrings = try await registeredAccounts().map { AccessKeyring(account: $0, source: CustodianSealing(custodian: environment.custodian)) }
        return HostProbes.agentRequests(AccessRequestReader.listing(of: rows, accounts: keyrings))
    }

    /// Replaces the stored body of `client`'s grant on `account` with `body` in the options' first form, sealed under the
    /// account's key for the row's own client, account and generation, so the grant still verifies.
    private func resealInFirstForm(_ body: GrantBody, client: ClientKey, account: AccountKey) async throws(ControlFailure) {
        let registry = try await accessRegistry()
        let found: StoredGrantRow?
        do throws(StoreFailure) {
            found = try await registry.snapshot().grants.first(where: { $0.client == client && $0.account == account })
        } catch {
            throw .hostFailure("setAgentGrantOptions could not read the grant rows: \(error)")
        }
        guard let row = found else {
            throw .hostFailure("setAgentGrantOptions: the written grant is not in the registry")
        }
        guard case .object(var object) = body.jsonValue(), case .object(var options) = object["options"] else {
            throw .hostFailure("setAgentGrantOptions: a grant body did not encode as an object")
        }
        options["asks"] = nil
        options["new_people"] = .string(body.options.asks[.newPeople].rawValue)
        options["joining"] = .string(body.options.asks[.joining].rawValue)
        object["options"] = .object(options)
        let keys = AccessKeyring(account: account, source: CustodianSealing(custodian: environment.custodian))
        let modules: SchemaModuleSet
        do {
            modules = try SchemaModuleSet.registryWithAgentAccess
        } catch {
            throw .hostFailure("setAgentGrantOptions could not name the registry's modules: \(error)")
        }
        do throws(StoreFailure) {
            let sealed = try keys.seal(JSONValue.object(object).encoded(), column: .grantBody, rowKey: row.bodyRowKey)
            let database = try await SharedDatabase.open(
                environment.paths.registry, kind: .registry, modules: modules, profile: environment.runtime.role.connectionProfile
            ).database
            try await database.write { txn throws(StoreFailure) in
                try txn.execute(FirstFormBodyUpdate.body, Parameters(sealed.bytes, client.bytes, Array(account.rawValue.utf8), row.generation))
            }
        } catch {
            throw .hostFailure("setAgentGrantOptions could not reseal the grant in the first form: \(error)")
        }
    }

    // MARK: - The app's reads and writer

    /// The app's grant writer over this root's registry module and the test Keychain's anchor item.
    func grantWriter() async throws(ControlFailure) -> AccessGrantWriter {
        guard case .app = environment.options.role else {
            throw .hostFailure("only the app writes agent access grants")
        }
        return AccessGrantWriter(
            registry: try await accessRegistry(), anchor: KeychainGrantAnchorWriter(backend: environment.keychain, item: environment.namespace.grantAnchorItem),
            sealing: CustodianSealing(custodian: environment.custodian), signals: environment.signals)
    }

    /// The registry's `agent_access` module.
    func accessRegistry() async throws(ControlFailure) -> AgentAccessRegistry {
        do {
            return try await AgentAccessRegistry.open(environment.paths, profile: environment.runtime.role.connectionProfile)
        } catch {
            throw .hostFailure("the agent access module could not be opened: \(error)")
        }
    }

    /// The request of the client `name` names, verified under the registered accounts' keys as the app lists it.
    private func verifiedRequest(named name: String) async throws(ControlFailure) -> VerifiedAccessRequest {
        let rows: [StoredAccessRequest]
        do throws(StoreFailure) {
            rows = try await environment.agentStore.accessRequests()
        } catch {
            throw .hostFailure("the access requests could not be read: \(error)")
        }
        let keyrings = try await registeredAccounts().map { AccessKeyring(account: $0, source: CustodianSealing(custodian: environment.custodian)) }
        for entry in AccessRequestReader.listing(of: rows, accounts: keyrings) {
            guard case .verified(let request) = entry, Self.names(request.identity, name) else {
                continue
            }
            return request
        }
        throw .hostFailure("no verified request of \(name)")
    }

    /// The client the registry holds under `name`.
    func clientRecord(named name: String) async throws(ControlFailure) -> AccessClientRecord {
        let registry = try await accessRegistry()
        let snapshot: AccessRegistrySnapshot
        do throws(StoreFailure) {
            snapshot = try await registry.snapshot()
        } catch {
            throw .hostFailure("the agent access module could not be read: \(error)")
        }
        guard let record = snapshot.clients.first(where: { Self.names($0.identity, name) }) else {
            throw .hostFailure("no client \(name) in the registry")
        }
        return record
    }

    /// The client's verified grant bodies by account, as the sheets read them.
    func currentGrants(of client: ClientKey) async throws(ControlFailure) -> [AccountKey: GrantBody] {
        let grants = try await grantReader()
        guard case .verified(let set) = await grants.current() else {
            throw .hostFailure("the grants do not verify now")
        }
        var bodies: [AccountKey: GrantBody] = [:]
        for grant in set.grants[client] ?? [] {
            bodies[grant.account] = grant.body
        }
        return bodies
    }

    /// The verified grant set as the app's sheets read it: the registry's module checked against the grant anchor and
    /// opened under each account's key, which also names each client from its verified row.
    func grantReader() async throws(ControlFailure) -> AgentAccessGrants {
        AgentAccessGrants(
            registry: try await accessRegistry(), anchor: KeychainGrantAnchor(backend: environment.keychain, item: environment.namespace.grantAnchorItem),
            sealing: CustodianSealing(custodian: environment.custodian), rooms: ProcessGrantRoomVisibility(access: access))
    }

    /// Writes `grants` as `client`'s whole grant set.
    func write(_ grants: [AccountKey: GrantBody], of client: AccessClientRecord, line: String) async throws(ControlFailure) {
        let writer = try await grantWriter()
        do {
            try await writer.setGrants(of: client, grants: grants)
        } catch {
            throw .hostFailure("\(line) could not write the grants: \(error)")
        }
    }

    /// The registered accounts, each with its sealing key published by a custody check.
    func registeredAccounts() async throws(ControlFailure) -> [AccountKey] {
        let rows: [RegisteredAccount]
        do throws(RegistryFailure) {
            rows = try await environment.registry.accounts()
        } catch {
            throw .hostFailure("the registry could not be read: \(error)")
        }
        for row in rows {
            await ensureSealingKey(of: row.key)
        }
        return rows.map(\.key)
    }

    /// When the user grants on `account`: the account's homeserver clock now, `nil` before any response gave it.
    private func grantTime(on account: AccountKey) -> ServerInstant? {
        guard case .known(let now) = environment.runtime.serverClocks.now(on: account) else {
            return nil
        }
        return now
    }

    /// A grant body at `scope`: the consented classes are the ones `scope` admits (the sheet's sentence, 4.5).
    private static func body(scope: AccessScope, options: GrantOptions, grantedAt: ServerInstant?) -> GrantBody {
        GrantBody(scope: scope, options: options, consentedClasses: admitted(by: scope), grantedAt: grantedAt)
    }

    /// The classes `scope` admits, with or without a Fabric-side step: what the sheet's sentence names (4.5).
    static func admitted(by scope: AccessScope) -> Set<ActionClass> {
        Set(ActionClass.allCases.filter { ScopeAdmission.admission(of: $0, at: scope) != .refused })
    }

    /// Whether `name` is `identity`'s key hex or display name.
    private static func names(_ identity: ClientIdentity, _ name: String) -> Bool {
        identity.key.hex == name || identity.displayName == name
    }

    /// The `scope` argument.
    private static func scope(_ arguments: JSONView, of command: String) throws(ControlFailure) -> AccessScope {
        guard let scope = AccessScope(rawValue: try arguments.required(String.self, "scope", of: command)) else {
            throw .badRequest("\(command) scope is read or readAndSend")
        }
        return scope
    }

    /// The `consented` argument: the named action classes, each one `scope` admits (with or without a Fabric-side
    /// step); every class `scope` admits when the member is absent. An unknown name, or a class `scope` refuses, is a bad
    /// request, so no line writes a consent the approval sheet could never show.
    private static func consented(_ arguments: JSONView, at scope: AccessScope, of command: String) throws(ControlFailure) -> Set<ActionClass> {
        guard let names = try arguments.optional([String].self, "consented", of: command) else {
            return admitted(by: scope)
        }
        var classes: Set<ActionClass> = []
        for name in names {
            guard let actionClass = ActionClass(rawValue: name) else {
                throw .badRequest("\(command) has an unknown consented class \(name)")
            }
            guard ScopeAdmission.admission(of: actionClass, at: scope) != .refused else {
                throw .badRequest("\(command) consents to \(name), which \(scope.rawValue) does not admit")
            }
            classes.insert(actionClass)
        }
        return classes
    }

    /// The `options` argument, each member optional with 4.2's default.
    private static func options(_ arguments: JSONView, of command: String) throws(ControlFailure) -> GrantOptions {
        guard let given = arguments[JSONKey("options")], !given.isNull else {
            return .defaults
        }
        let defaults = GrantOptions.defaults
        var asks = AskChoices.everything
        let names: [(String, AskKind)] = [
            ("newPeople", .newPeople), ("creating", .creating), ("joining", .joining), ("invitations", .invitations), ("renaming", .renaming),
            ("displayName", .displayName),
        ]
        for (key, kind) in names {
            if let choice: AskFirst = try option(given, key, of: command) {
                asks = asks.setting(kind, to: choice)
            }
        }
        return GrantOptions(
            encrypted: try option(given, "encrypted", of: command) ?? defaults.encrypted, asks: asks, files: try option(given, "files", of: command) ?? defaults.files,
            sends: try option(given, "sends", of: command) ?? defaults.sends, pushes: try option(given, "pushes", of: command) ?? defaults.pushes)
    }

    /// One option by its stored name, absent when the member is.
    private static func option<Option: GrantOptionName>(_ view: JSONView, _ key: String, of command: String) throws(ControlFailure) -> Option? {
        guard let text = try view.optional(String.self, JSONKey(key), of: command) else {
            return nil
        }
        guard let option = Option(rawValue: text) else {
            throw .badRequest("\(command) has an unknown \(key) option \(text)")
        }
        return option
    }
}

/// The custodian's sealing keys answer agent access's MACs and seals in the host (4.3, 4.8), as `ProcessAccess` hands
/// them to the agent.
struct CustodianSealing: AccountSealingSource {
    /// The host's custodian.
    let custodian: KeyCustodian

    /// The sealing key of `account` as the custodian knows it.
    func sealing(for account: AccountKey) -> any SealingKeyProvider {
        custodian.sealingKey(for: account)
    }
}

/// Replaces one grant row's body (`setAgentGrantOptions` with `"form": "first"`).
private enum FirstFormBodyUpdate: StoreStatement {
    /// The body of the row of a client, an account and a generation.
    case body

    /// The body, the client key, the account key, the generation.
    typealias Bindings = Parameters<[UInt8], [UInt8], [UInt8], Int64>

    /// The SQL.
    var sql: StaticString { "UPDATE access_grant SET body = ? WHERE client_key = ? AND account_key = ? AND generation = ?" }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}
