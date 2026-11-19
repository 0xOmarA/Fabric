package import FabricCore
package import FabricStore
internal import FabricJSON
internal import os

/// Why the app's grant writer stopped (agent access 4.3). Nothing it reports leaves a grant row that the anchor does
/// not accept: it stages the anchor before the rows and stops before the rows when staging fails.
package enum GrantWriteFailure: Error, Sendable, Hashable {
    /// The registry could not be read or written.
    case storage
    /// The anchor item could not be read or written.
    case anchor(GrantAnchorFailure)
    /// An account's sealing key cannot be read now, so its grant cannot be sealed or anchored.
    case keyUnavailable(AccountKey)
    /// Another writer kept moving the module generation; nothing was written.
    case contended
    /// No account of the approval verified on the request row (4.3: Allow only where the row's MAC verifies).
    case nothingToApprove
    /// The request's client already has a decision (`answer(_:_:)`): the request was answered, so a second answer
    /// (an Escape that lands after Allow) never overwrites the first.
    case alreadyDecided
    /// The client is not approved, or holds no grant that verifies now, so there is nothing to change.
    case nothingToEdit
}

/// The answer to a pending request on its approval sheet (agent access 4.4 step 5).
package enum RequestAnswer: Sendable, Hashable {
    /// Allow, with the grants of the ticked accounts.
    case allow([AccountKey: GrantBody])
    /// Don't Allow.
    case deny
}

/// The app's only writer of agent access's registry module (agent access 4.3, 4.4, 4.6, 11; CR-W12-51): it approves,
/// denies and removes clients, records step answers and control requests with their MACs, and anchors every account's
/// grant set in the Keychain item `agent-access.grant-anchor`.
///
/// Built only by the app role's composition from its registry writer: lint L36 (AA-L6) refuses any reference to it
/// from `FabricAgentAccess`, `FabricAgentRole` and `FabricPlatform`, so the agent never writes a grant. It is also the
/// only builder of W12.7c's `StepConsentSubmitter`.
///
/// Every grant write runs the anchor's order: for each account whose set changes it stages the MAC of the new set as
/// `next`, then writes the rows in one transaction that moves the module generation by compare-and-set from the one
/// the new set was computed at, then promotes `next` to `current` (an account whose set became empty loses its
/// entry). A crash between the steps leaves the rows equal to `next` or `current`, both accepted. A crash after the rows
/// and before the promotion leaves `next` as the only MAC the rows match, so `repairAnchor()` promotes it at launch and
/// before every write stages another `next` over it (C-18). Every write posts `agentAccessChanged`.
///
/// ```swift
/// let writer = AccessGrantWriter(registry: registry, anchor: anchor, sealing: custodian, signals: signals)
/// try await writer.approve(request, grants: [account: body])
/// ```
package actor AccessGrantWriter: StepAnswerRecording {
    /// How many times a write retries after another writer moved the generation.
    static let attempts = 3

    /// The module.
    private let registry: AgentAccessRegistry
    /// The anchor.
    private let anchor: any GrantAnchorWriting
    /// The accounts' keys.
    private let sealing: any AccountSealingSource
    /// Where `agentAccessChanged` is posted.
    private let signals: any ProcessSignals

    /// The writer, built by the app role's composition only.
    package init(registry: AgentAccessRegistry, anchor: any GrantAnchorWriting, sealing: any AccountSealingSource, signals: any ProcessSignals) {
        self.registry = registry
        self.anchor = anchor
        self.sealing = sealing
        self.signals = signals
    }

    /// Allow (4.4 step 5): writes `approved` and the grants of the accounts whose request MAC verified (`grants` names
    /// the ticked accounts; any other is left out), re-anchors and signals.
    package func approve(_ request: VerifiedAccessRequest, grants: [AccountKey: GrantBody]) async throws(GrantWriteFailure) {
        let allowed = grants.filter { request.verifiedAccounts.contains($0.key) }
        guard !allowed.isEmpty else {
            throw .nothingToApprove
        }
        try await writeClient(request.identity, decision: .approved, grants: allowed)
    }

    /// Changes an approved client's grants (Settings > Agents: scope, options, accounts), keeping its identity.
    package func setGrants(of client: AccessClientRecord, grants: [AccountKey: GrantBody]) async throws(GrantWriteFailure) {
        try await writeClient(client.identity, decision: .approved, grants: grants)
    }

    /// Changes each grant of the approved `client` in place (Settings > Agents: access, pushes, asks; audit T-28): every
    /// attempt reads the module, verifies the client's grants against the anchor, gives `edit` each grant as it is
    /// stored now and writes what it returns expecting that read's generation; a write that finds the generation moved
    /// reads again and edits again. So of two quick changes the later one is applied to what the earlier one wrote, and
    /// neither undoes the other. A client that is not approved or holds no grant that verifies writes nothing
    /// (`nothingToEdit`).
    package func editGrants(of client: ClientKey, _ edit: @Sendable (VerifiedGrant) async -> GrantBody) async throws(GrantWriteFailure) {
        for _ in 0..<Self.attempts {
            let snapshot = try await snapshot()
            let anchored: Result<GrantAnchorContents, GrantAnchorFailure>
            do throws(GrantAnchorFailure) {
                anchored = .success(try await anchor.contents())
            } catch {
                anchored = .failure(error)
            }
            guard case .verified(let set) = GrantVerifier.verify(snapshot, anchor: anchored, sealing: sealing), let record = set.clients[client],
                case .approved = record.decision, let current = set.grants[client], !current.isEmpty
            else {
                throw .nothingToEdit
            }
            var edited: [AccountKey: GrantBody] = [:]
            for grant in current {
                edited[grant.account] = await edit(grant)
            }
            let grants = edited
            let identity = record.identity
            let written = try await attempt(on: snapshot, dropping: client, replacing: grants) { expected throws(StoreFailure) in
                try await self.registry.writeClient(identity, decision: .approved, grants: try self.sealed(grants, of: client, at: expected + 1), expecting: expected)
            }
            if written {
                return
            }
        }
        throw .contended
    }

    /// Don't Allow (4.4 step 5): writes `denied`, with no grants, re-anchors and signals.
    package func deny(_ request: VerifiedAccessRequest) async throws(GrantWriteFailure) {
        try await writeClient(request.identity, decision: .denied, grants: [:])
    }

    /// The approval sheet's answer to `request` (4.4 step 5): `approve` or `deny`, written only while the request's
    /// client has no decision. The check reads the same snapshot whose generation the write expects, so of two answers
    /// to one request the first written stands and the other throws `alreadyDecided`, also when they race: a write that
    /// lost the compare-and-set reads the module again and finds the decision.
    package func answer(_ request: VerifiedAccessRequest, _ answer: RequestAnswer) async throws(GrantWriteFailure) {
        switch answer {
        case .allow(let grants):
            let allowed = grants.filter { request.verifiedAccounts.contains($0.key) }
            guard !allowed.isEmpty else {
                throw .nothingToApprove
            }
            try await writeClient(request.identity, decision: .approved, grants: allowed, undecidedOnly: true)
        case .deny:
            try await writeClient(request.identity, decision: .denied, grants: [:], undecidedOnly: true)
        }
    }

    /// Remove… (4.6): deletes the client's row and grants, re-anchors and signals. With `file`, the same write asks the
    /// agent, under one MAC per account in `accounts`, to delete the client's request rows of that `agent.sqlite`, so
    /// the app leaves Settings › Agents until it asks again.
    package func remove(_ client: ClientKey, forgetting file: AgentFileID? = nil, accounts: [AccountKey] = []) async throws(GrantWriteFailure) {
        let keys = accounts.map { AccessKeyring(account: $0, source: sealing) }
        try await rewrite(dropping: client, replacing: [:]) { expected throws(StoreFailure) in
            try await self.registry.deleteClient(client, expecting: expected, forgetting: file) { request throws(StoreFailure) in
                try Self.macs(of: request, under: keys)
            }
        }
    }

    /// Rewrites every approval whose grants are stored in the options' first form (no `asks`, as builds before the six
    /// asks wrote them) into the second form, with every ask on, which this build already reads them as; answers how many
    /// programs were rewritten. The app runs it at each launch, before its background part is registered: an older
    /// build's code cannot open the second form, so an older background part still running after an update stops acting
    /// for those programs at its next request (it re-reads the module's generation, which the rewrite moves) instead of
    /// acting on the old form's "don't ask". A program with any grant that does not open is left as it is, so no grant is
    /// dropped by the rewrite; the import gate still refuses its commands that lack an approval (`AgentAskImportGate`).
    package func resealFirstForm() async throws(GrantWriteFailure) -> Int {
        let snapshot = try await snapshot()
        var rewritten = 0
        for client in snapshot.clients where client.decision == .approved {
            let rows = snapshot.grants.filter { $0.client == client.identity.key }
            var bodies: [AccountKey: GrantBody] = [:]
            var firstForm = false
            var allOpen = !rows.isEmpty
            for row in rows {
                let keys = AccessKeyring(account: row.account, source: sealing)
                guard let plaintext = try? keys.unseal(SealedBlob(bytes: row.body), column: .grantBody, rowKey: row.bodyRowKey),
                    let document = try? JSONDocument.parse(plaintext), let body = try? GrantBody(json: document.root)
                else {
                    allOpen = false
                    continue
                }
                if (try? document.root.member("options").member("asks")) == nil {
                    firstForm = true
                }
                bodies[row.account] = body
            }
            guard firstForm else {
                continue
            }
            guard allOpen else {
                Log.agentAccess.error("an approval in the options' first form has a grant that does not open; it is left as it is")
                continue
            }
            try await setGrants(of: client, grants: bodies)
            rewritten += 1
        }
        return rewritten
    }

    /// Records `answer` to the step row `terms` describe, the one the person was shown, with its MAC under the
    /// account's control key over the answer and every term (4.7), and signals.
    package func record(_ answer: StepAnswer, to terms: StepAnswerTerms) async throws(StoreFailure) {
        let id = ControlRequestID.random()
        let mac = try AccessKeyring(account: terms.account, source: sealing).mac(.control, over: terms.message(answering: answer))
        try await registry.writeStepAnswer(id, step: terms.step, answer: answer, mac: mac, account: terms.account)
        signals.post(.agentAccessChanged)
    }

    /// The person's answer to the ask `shown` describes, as the ask card or the step sheet gives it (4.7): recorded only
    /// while that very row still waits for an answer in `steps` (`agent.sqlite`). An ask the program withdrew, one that
    /// lapsed or one already answered records nothing and says which, so the window can say why nothing happened; an ask
    /// whose row is gone, or is no longer the row that was shown, is `unknown`.
    package func answer(_ answer: StepAnswer, to shown: StepAnswerTerms, steps: AgentStatusStore) async throws(StoreFailure) -> StepAnswerOutcome {
        guard let row = try await steps.accessStep(shown.step), StepAnswerTerms(row: row) == shown else {
            return .unknown
        }
        switch row.state {
        case .pending:
            try await record(answer, to: shown)
            return .recorded
        case .withdrawn: return .notWaiting(.withdrawn)
        case .expired: return .notWaiting(.lapsed)
        case .allowed, .refused, .done: return .notWaiting(.answered)
        }
    }

    /// Clear History… (11): asks the agent to delete the activity rows of `file` below `beforeSeq`, with one MAC per
    /// account in `accounts`, and signals.
    package func clearActivity(of file: AgentFileID, before beforeSeq: Int64, accounts: [AccountKey]) async throws(GrantWriteFailure) {
        try await writeControl(.clearActivity(file: file, beforeSeq: beforeSeq), accounts: accounts)
    }

    /// Forget All Apps… (4.6, 11): stages every account's empty set, then in one transaction deletes every client and
    /// grant row and writes the `forget_all` request for `file` (one MAC per account in `accounts`) at the generation
    /// that transaction moves to, then deletes the anchor and signals. The request names the module's generation as it
    /// stands after the deletion, so the agent applies it; any later write to the module (an approval) makes it stale.
    package func forgetAll(of file: AgentFileID, accounts: [AccountKey]) async throws(GrantWriteFailure) {
        let keys = accounts.map { AccessKeyring(account: $0, source: sealing) }
        let id = ControlRequestID.random()
        for _ in 0..<Self.attempts {
            let snapshot = try await snapshot()
            _ = try await repairAnchor(against: snapshot)
            for account in Set(snapshot.grants.map(\.account)) {
                try await stage([], for: account)
            }
            let write = try await storage({ () async throws(StoreFailure) in
                try await self.registry.forgetEveryClient(id, file: file, expecting: snapshot.generation) { request throws(StoreFailure) in
                    try Self.macs(of: request, under: keys)
                }
            })
            switch write {
            case .generationMoved:
                continue
            case .written:
                do {
                    try await anchor.deleteAll()
                } catch {
                    throw .anchor(error)
                }
                signals.post(.agentAccessChanged)
                return
            }
        }
        throw .contended
    }

    /// The step-consent submitter over this writer's answers (4.7): the only way to build one.
    package func stepConsentSubmitter(
        steps: any AppStepReading, grants: any StepGrantReading, consents: any StepConsentRule, inbox: any ConsentedSubmission
    ) -> StepConsentSubmitter {
        StepConsentSubmitter(answers: self, steps: steps, grants: grants, consents: consents, inbox: inbox)
    }

    // MARK: - Private

    /// Writes `identity` with `decision` and exactly `grants`; with `undecidedOnly`, only while the client has no
    /// decision.
    private func writeClient(
        _ identity: ClientIdentity, decision: ClientDecision, grants: [AccountKey: GrantBody], undecidedOnly: Bool = false
    ) async throws(GrantWriteFailure) {
        let key = identity.key
        try await rewrite(dropping: key, replacing: grants, undecidedOnly: undecidedOnly) { expected throws(StoreFailure) in
            try await self.registry.writeClient(identity, decision: decision, grants: try self.sealed(grants, of: key, at: expected + 1), expecting: expected)
        }
    }

    /// `grants` of `client` sealed for the rows of module generation `generation`.
    private nonisolated func sealed(_ grants: [AccountKey: GrantBody], of client: ClientKey, at generation: Int64) throws(StoreFailure) -> [AccountKey: [UInt8]] {
        var sealed: [AccountKey: [UInt8]] = [:]
        for (account, body) in grants {
            let rowKey = StoredGrantRowKey(client: client, account: account, generation: generation)
            sealed[account] = try GrantVerifier.seal(body, for: rowKey, keys: AccessKeyring(account: account, source: sealing))
        }
        return sealed
    }

    /// Finishes the promotion a kill interrupted (agent access 4.3; C-18): every account whose anchor entry has a `next`
    /// that its stored grant rows match gets `next` promoted to `current`, or its entry removed when it has no row, so the
    /// rows match `current` again and the next write may stage over `next`. Runs at every launch and before each write
    /// stages. An account whose key cannot be read now is left for the next run; a registry with no grant row has nothing
    /// to keep and reads no anchor. The accounts repaired, sorted.
    @discardableResult
    package func repairAnchor() async throws(GrantWriteFailure) -> [AccountKey] {
        try await repairAnchor(against: try await snapshot())
    }

    /// `repairAnchor()` against the rows of `snapshot`.
    private func repairAnchor(against snapshot: AccessRegistrySnapshot) async throws(GrantWriteFailure) -> [AccountKey] {
        guard !snapshot.grants.isEmpty else {
            return []
        }
        let contents: GrantAnchorContents
        do {
            contents = try await anchor.contents()
        } catch {
            throw .anchor(error)
        }
        guard case .present(let entries) = contents else {
            return []
        }
        var repaired: [AccountKey] = []
        for (account, entry) in entries {
            guard let next = entry.next else {
                continue
            }
            let rows = snapshot.grants.filter { $0.account == account }
            guard let mac = try? GrantSetDigest.mac(of: rows, keys: AccessKeyring(account: account, source: sealing)), mac == next else {
                continue
            }
            do {
                if rows.isEmpty {
                    try await anchor.remove(account)
                } else {
                    try await anchor.promote(account)
                }
            } catch {
                throw .anchor(error)
            }
            repaired.append(account)
        }
        if !repaired.isEmpty {
            Log.agentAccess.notice("an interrupted grant write was finished for \(repaired.count, privacy: .public) account(s)")
        }
        return repaired.sorted { $0.rawValue < $1.rawValue }
    }

    /// One anchored rewrite of `client`'s grants to `replacing` (empty to delete them): stage, write, promote. With
    /// `undecidedOnly`, every attempt first checks that the snapshot it writes against holds no decision of `client`.
    private func rewrite(
        dropping client: ClientKey, replacing grants: [AccountKey: GrantBody], undecidedOnly: Bool = false,
        write: @Sendable (Int64) async throws(StoreFailure) -> ModuleWrite
    ) async throws(GrantWriteFailure) {
        for _ in 0..<Self.attempts {
            let snapshot = try await snapshot()
            if undecidedOnly, snapshot.clients.contains(where: { $0.identity.key == client }) {
                throw .alreadyDecided
            }
            if try await attempt(on: snapshot, dropping: client, replacing: grants, write: write) {
                return
            }
        }
        throw .contended
    }

    /// One attempt of an anchored rewrite against `snapshot`: an interrupted promotion finished first, then stage, write
    /// expecting its generation, promote. Whether it was written; `false` when the generation moved, so the caller reads
    /// again.
    private func attempt(
        on snapshot: AccessRegistrySnapshot, dropping client: ClientKey, replacing grants: [AccountKey: GrantBody],
        write: @Sendable (Int64) async throws(StoreFailure) -> ModuleWrite
    ) async throws(GrantWriteFailure) -> Bool {
        _ = try await repairAnchor(against: snapshot)
        let next = snapshot.generation + 1
        let kept = snapshot.grants.filter { $0.client != client }
        let replaced = grants.keys.map { StoredGrantRow(client: client, account: $0, generation: next, body: []) }
        let affected = Set(snapshot.grants.filter { $0.client == client }.map(\.account)).union(grants.keys)
        var sets: [AccountKey: [StoredGrantRow]] = [:]
        for account in affected {
            sets[account] = (kept + replaced).filter { $0.account == account }
            try await stage(sets[account] ?? [], for: account)
        }
        switch try await storage({ () async throws(StoreFailure) in try await write(snapshot.generation) }) {
        case .generationMoved:
            return false
        case .written:
            for (account, rows) in sets {
                do {
                    if rows.isEmpty {
                        try await anchor.remove(account)
                    } else {
                        try await anchor.promote(account)
                    }
                } catch {
                    throw .anchor(error)
                }
            }
            signals.post(.agentAccessChanged)
            return true
        }
    }

    /// Stages the MAC of `rows` as `account`'s next anchor entry.
    private func stage(_ rows: [StoredGrantRow], for account: AccountKey) async throws(GrantWriteFailure) {
        let mac: AccessMAC
        do {
            mac = try GrantSetDigest.mac(of: rows, keys: AccessKeyring(account: account, source: sealing))
        } catch {
            throw .keyUnavailable(account)
        }
        do {
            try await anchor.stage(mac, for: account)
        } catch {
            throw .anchor(error)
        }
    }

    /// Writes a clear request with one MAC per account.
    private func writeControl(_ action: ControlAction, accounts: [AccountKey]) async throws(GrantWriteFailure) {
        let keys = accounts.map { AccessKeyring(account: $0, source: sealing) }
        _ = try await storage({ () async throws(StoreFailure) in
            try await self.registry.writeControl(ControlRequestID.random(), action: action) { request throws(StoreFailure) in
                try Self.macs(of: request, under: keys)
            }
        })
        signals.post(.agentAccessChanged)
    }

    /// One MAC per account of `keys` over `request` under its control key (11).
    private static func macs(of request: ControlRequest, under keys: [AccessKeyring]) throws(StoreFailure) -> [AccountKey: AccessMAC] {
        var macs: [AccountKey: AccessMAC] = [:]
        for keyring in keys {
            macs[keyring.account] = try keyring.mac(.control, over: request.message)
        }
        return macs
    }

    /// The module's snapshot.
    private func snapshot() async throws(GrantWriteFailure) -> AccessRegistrySnapshot {
        try await storage({ () async throws(StoreFailure) in try await self.registry.snapshot() })
    }

    /// Runs a registry call, mapping its failure.
    private func storage<Value: Sendable>(_ call: () async throws(StoreFailure) -> Value) async throws(GrantWriteFailure) -> Value {
        do {
            return try await call()
        } catch {
            Log.agentAccess.error("the agent-access registry module could not be written: \(cases: error)")
            throw .storage
        }
    }
}
