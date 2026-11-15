internal import FabricAccount
package import FabricCore
internal import FabricJSON
package import FabricRuntime
internal import FabricStore
internal import FabricWork
internal import os

/// Fabric-side steps through the gateway (agent access 4.6, 4.7, 5.9 step 14).
///
/// Storing: the payload's class is resolved and checked as a plan's is, except that a class that needs a step is
/// admitted here (and only here); a pending step of the same client, account, tool and argument digest is joined, so a
/// model that retries without `client_request_id` never makes a second step; the charges are taken; the step id is
/// random or derived from `client_request_id` (a retry finds the same step; the same id with other arguments is
/// `request_id_conflict`), the `CommandID` is derived from the step id, the `access_operation` row is written, and the
/// step and its prepared command are sealed together in the `access_step` row. Nothing is submitted.
///
/// Settling, which a call's wait, `get_operation` and the agent's step runner all do through one function: a pending
/// step past its expiry is `expired`; a verified answer moves it to `allowed` or `refused`; an allowed step whose
/// command the inbox already holds is `done` (the app submitted it, or a submission before a restart did); otherwise
/// `StepAllowCheck` runs and the agent submits the command (a `needsConsent` kind waits for the app) or withdraws the
/// step. Every state change is a compare-and-set, so an answer, a withdrawal and a submission that race leave one in
/// effect, and the `CommandID` from the step id makes a second submission a no-op at the inbox.
extension CommandGateway {
    /// Step 14 for an `afterFabricStep` plan: the stored or joined step.
    func storeStep(
        _ step: FabricStep, _ prepared: PreparedCommand, charges: [AccessRateClass], call: CommandCall, request: ClientRequestID?,
        after fileStep: StepID?
    ) async throws(ToolError) -> StoredStep {
        let account = try await operations.operations(for: call.grant.account)
        let resolved = try await resolvedClass(of: prepared, under: call.grant, on: account)
        let shown = try Self.checkStepClass(resolved, step: step, call: call)
        let tag = try Self.tag(call.tool)
        let keys = try await keys.keys(for: call.grant.account)
        if let pending = try await openStep(client: call.client, account: call.grant.account, tool: tag, arguments: call.digest) {
            return StoredStep(row: pending, joined: true)
        }
        let source: StepIDSource? = fileStep.map(StepIDSource.after) ?? request.map(StepIDSource.request)
        let id: StepID
        if let source {
            id = try StepSealer.derivedStep(source, client: call.client, account: call.grant.account, tool: call.tool, keys: keys)
        } else {
            id = StepID.random()
        }
        if source != nil, let earlier = try await storedStep(id) {
            guard earlier.arguments == call.digest, earlier.client == call.client, earlier.tool == tag else {
                throw .requestIdConflict
            }
            return StoredStep(row: earlier, joined: true)
        }
        let command = try StepSealer.command(of: id, keys: keys)
        let origin = AgentAccessOrigin(client: call.client, tool: tag, arguments: call.digest)
        let submission = StepSubmission(
            command: StepCommand(
                id: command, kind: prepared.kind, payloadVersion: prepared.payloadVersion, lane: prepared.lane, origin: origin, payload: prepared.payload),
            actionClass: resolved, submitter: StepSubmitter(prepared.consent), room: prepared.room)
        let body = StepBody(step: shown, action: .submit(submission), activationTokenHash: StepSealer.hash(StepSealer.activationToken(of: id, keys: keys)))
        // Charged only for a step this call stores, so a retry that joins its step is not charged again (12.1).
        let charged = try await charge(charges, call: call)
        do throws(ToolError) {
            let row = try await insert(
                body, id: id, command: command, client: call.client, clientName: call.clientName, account: call.grant.account, tool: tag,
                arguments: call.digest, keys: keys)
            return StoredStep(row: row, joined: false)
        } catch {
            await quotas.refund(charged)
            throw error
        }
    }

    /// Stores the framework's `file_from_this_mac` step for one file (7.7), or joins the open step of the same file:
    /// its argument digest covers the path and the file's identity, so a changed file asks again.
    func storeFileStep(
        _ step: FabricStep, approval: FileReadApproval, arguments: ArgumentDigest, call: FileStepCall
    ) async throws(ToolError) -> StoredStep {
        let tag = try Self.tag(call.tool)
        if let pending = try await openStep(client: call.client, account: call.grant.account, tool: tag, arguments: arguments) {
            return StoredStep(row: pending, joined: true)
        }
        let keys = try await keys.keys(for: call.grant.account)
        let id = StepID.random()
        let command = try StepSealer.command(of: id, keys: keys)
        let body = StepBody(step: step, action: .readFile(approval), activationTokenHash: StepSealer.hash(StepSealer.activationToken(of: id, keys: keys)))
        let row = try await insert(
            body, id: id, command: command, client: call.client, clientName: call.clientName, account: call.grant.account, tool: tag, arguments: arguments,
            keys: keys)
        return StoredStep(row: row, joined: false)
    }

    /// Brings `row` up to date (see the type's comment) and answers the row as it now stands.
    func settle(_ row: AccessStepRow) async throws(ToolError) -> AccessStepRow {
        var current = row
        if current.state.isOpen, case .known(let now) = await steps.serverClock.now(on: current.account), now >= current.expiresAt {
            current = try await move(current, from: [.pending, .allowed], to: .expired)
        }
        if current.state == .pending {
            let answer: StepAnswer?
            do {
                answer = try await steps.answers.answer(to: current.id, on: current.account)
            } catch {
                throw ToolError(store: error)
            }
            switch answer {
            case .allowed: current = try await move(current, from: [.pending], to: .allowed)
            case .refused: current = try await move(current, from: [.pending], to: .refused)
            case nil: break
            }
        }
        guard current.state == .allowed else {
            if !current.state.isOpen {
                await steps.elicitations.completed(current.id)
            }
            return current
        }
        await steps.elicitations.completed(current.id)
        let keys = try await keys.keys(for: current.account)
        guard let body = StepSealer.open(current, keys: keys) else {
            Log.agentAccess.fault("a step body did not open with its own binding; withdrawn")
            return try await move(current, from: [.allowed], to: .withdrawn)
        }
        let account = try await operations.operations(for: current.account)
        if case .found = try await lookupInbox(current.command, on: account) {
            return try await move(current, from: [.allowed], to: .done)
        }
        guard case .submit(let submission) = body.action else {
            return current
        }
        let checked = AllowCheckedStep(client: current.client, account: current.account, body: body)
        if case .withdraw = await StepAllowCheck.verdict(for: checked, state: current.state, grants: steps.grants) {
            return try await move(current, from: [.allowed], to: .withdrawn)
        }
        guard submission.submitter == .agent else {
            return current
        }
        do {
            _ = try await account.submit(submission.command.command)
        } catch {
            throw ToolError(submitting: error)
        }
        return try await move(current, from: [.allowed], to: .done)
    }

    /// The step-derived operation `id` as a record, when a step names it: its command's record once the inbox holds
    /// it, otherwise the step's own state (`waiting(for_you_in_fabric)` while open, `cancelled` once refused, withdrawn
    /// or expired). `nil` when no step names it.
    func stepOperation(_ id: CommandID, on account: any AccountOperations) async throws(ToolError) -> OperationRecord? {
        let row: AccessStepRow?
        do {
            row = try await steps.store.step(command: id)
        } catch {
            throw ToolError(store: error)
        }
        guard let row else {
            return nil
        }
        let settled = try await settle(row)
        let keys = try await keys.keys(for: settled.account)
        guard let body = StepSealer.open(settled, keys: keys) else {
            return nil
        }
        let origin = AgentAccessOrigin(client: settled.client, tool: settled.tool, arguments: settled.arguments)
        let kind: CommandKindID
        let payload: JSONValue?
        switch body.action {
        case .submit(let submission):
            if settled.state == .done, case .found(let record) = try await lookupInbox(id, on: account) {
                return record
            }
            kind = submission.command.kind
            payload = submission.command.payload
        case .readFile:
            kind = Self.fileStepKind
            payload = nil
        }
        let status: KindStatus =
            switch settled.state {
            case .pending, .allowed: .waiting(.forYouInFabric)
            case .done: .queued
            case .refused, .withdrawn, .expired: .cancelled
            }
        let approval: StepApproval? =
            switch settled.state {
            case .pending, .allowed: .waiting(until: settled.expiresAt)
            case .done: nil
            case .refused: .refused
            case .withdrawn: .withdrawn
            case .expired: .timedOut(at: settled.expiresAt)
            }
        return OperationRecord(command: id, kind: kind, origin: .agentAccess(origin), payload: payload, status: status, approval: approval)
    }

    /// The cancel route for a step (7.3): an open step of the caller's is withdrawn, so a later Allow submits nothing;
    /// whether a step named the operation.
    func withdrawStep(_ id: CommandID, client: ClientKey) async throws(ToolError) -> Bool {
        let row: AccessStepRow?
        do {
            row = try await steps.store.step(command: id)
        } catch {
            throw ToolError(store: error)
        }
        guard let row, row.client == client else {
            return false
        }
        _ = try await move(row, from: [.pending, .allowed], to: .withdrawn)
        await steps.elicitations.completed(row.id)
        return true
    }

    /// The agent's step runner (4.7): settles every open step, so an answer given while no call waits is acted on (an
    /// allowed step submitted, a step the app submitted marked done, a refused or expired one closed). The composition
    /// runs it at each change of the answers and at start (W12.7e).
    func settleOpenSteps() async throws(ToolError) {
        let open: [AccessStepRow]
        do {
            open = try await steps.store.openSteps()
        } catch {
            throw ToolError(store: error)
        }
        for row in open {
            _ = try await settle(row)
        }
    }

    /// On a change of agent access (4.6): every open step the allow check now refuses is withdrawn, whatever its answer.
    func withdrawStepsAfterAccessChange() async throws(ToolError) {
        let open: [AccessStepRow]
        do {
            open = try await steps.store.openSteps()
        } catch {
            throw ToolError(store: error)
        }
        for row in open {
            let keys = try await keys.keys(for: row.account)
            guard let body = StepSealer.open(row, keys: keys) else {
                _ = try await move(row, from: [.pending, .allowed], to: .withdrawn)
                continue
            }
            let checked = AllowCheckedStep(client: row.client, account: row.account, body: body)
            if case .withdraw = await StepAllowCheck.verdict(for: checked, state: .allowed, grants: steps.grants) {
                _ = try await move(row, from: [.pending, .allowed], to: .withdrawn)
                await steps.elicitations.completed(row.id)
            }
        }
    }

    /// Follows `row` up to `wait` on the answers' change feed and the account's: settles at each change and stops once
    /// the step leaves `pending`, or the wait passes on the injected clock; never polls.
    func followStep(_ row: AccessStepRow, wait: Duration) async throws(ToolError) -> AccessStepRow {
        let first = try await settle(row)
        guard first.state == .pending, wait > .zero else {
            return first
        }
        let time = time
        let answers = steps.answers
        let followed = await withTrackedTaskGroup(in: time.activity, of: StepFollowResult.self) { group in
            group.addTask("access.step.answers") {
                var changes = answers.changes().makeAsyncIterator()
                var latest = first
                while latest.state == .pending {
                    guard await changes.next() != nil else {
                        return .settled(latest)
                    }
                    do throws(ToolError) {
                        latest = try await self.settle(latest)
                    } catch {
                        return .failed(error)
                    }
                }
                return .settled(latest)
            }
            group.addTask("access.step.deadline") {
                try? await time.continuous.sleep(for: wait)
                return .deadline
            }
            let result = await group.next() ?? .deadline
            group.cancelAll()
            return result
        }
        switch followed {
        case .settled(let latest): return latest
        case .failed(let error): throw error
        case .deadline: return try await settle(first)
        }
    }

    /// The kind a file step's operation reads as before its tool's command exists.
    static let fileStepKind = CommandKindID("agentAccess.fileStep")

    /// The class checks of a step plan (4.2): the payload's class is one of the tool's, consented and not refused by the
    /// scope; a class that needs a step gets the step with its prepared command shown.
    private static func checkStepClass(_ resolved: ActionClass, step: FabricStep, call: CommandCall) throws(ToolError) -> FabricStep {
        guard call.classes.contains(resolved), call.grant.consentedClasses.contains(resolved) else {
            throw refusal("a step plan's payload acts in a class its tool or grant does not cover")
        }
        switch ScopeAdmission.admission(of: resolved, at: call.grant.scope) {
        case .admitted: return step
        case .admittedWithFabricStep: return step.showingPreparedCommand
        case .refused: throw refusal("a step plan's payload acts in a class the grant's scope refuses")
        }
    }

    /// The row of step `id`, when one exists.
    private func storedStep(_ id: StepID) async throws(ToolError) -> AccessStepRow? {
        do {
            return try await steps.store.step(id)
        } catch {
            throw ToolError(store: error)
        }
    }

    /// The open step matching a call.
    private func openStep(client: ClientKey, account: AccountKey, tool: CommandTag, arguments: ArgumentDigest) async throws(ToolError) -> AccessStepRow? {
        do {
            return try await steps.store.openStep(client: client, account: account, tool: tool, arguments: arguments)
        } catch {
            throw ToolError(store: error)
        }
    }

    /// Writes the index row and the sealed step row, then posts the step's `fab1.a.step` notice with its activation
    /// token, so the user learns of it whether or not the client shows its elicitation (2.7, 4.7); the row now stored
    /// for `id`.
    private func insert(
        _ body: StepBody, id: StepID, command: CommandID, client: ClientKey, clientName: String, account: AccountKey, tool: CommandTag,
        arguments: ArgumentDigest, keys: AccountAccessKeys
    ) async throws(ToolError) -> AccessStepRow {
        guard case .known(let now) = await steps.serverClock.now(on: account) else {
            throw .waitingForOwner
        }
        let unsealed = AccessStepRow(
            id: id, client: client, account: account, kind: body.step.kind, tool: tool, arguments: arguments, command: command, state: .pending,
            body: SealedStepBody(bytes: []), expiresAt: now.advanced(by: StepServices.lifetime))
        let row = AccessStepRow(
            id: id, client: client, account: account, kind: body.step.kind, tool: tool, arguments: arguments, command: command, state: .pending,
            body: try StepSealer.seal(body, binding: unsealed.bodyBinding, keys: keys), expiresAt: unsealed.expiresAt)
        let stored: AccessStepRow
        do {
            try await index.record(AccessOperationEntry(command: command, account: account, tool: tool))
            let display = steps.displays?.sealed(body, id: id, account: account, clientName: clientName)
            stored = try await steps.store.insertStep(row, display: display)
        } catch {
            throw ToolError(store: error)
        }
        do {
            let token = try ActivationToken(bytes: StepSealer.activationToken(of: id, keys: keys))
            await notices.post(.step(AccessStepNotice(step: id, account: account, client: clientName, token: token)))
        } catch {
            Log.agentAccess.fault("a step's activation token had the wrong length; no step notice was posted")
        }
        return stored
    }

    /// Moves `row` by compare-and-set and answers the row as stored afterwards.
    private func move(_ row: AccessStepRow, from: Set<StepState>, to state: StepState) async throws(ToolError) -> AccessStepRow {
        do {
            _ = try await steps.store.moveStep(row.id, from: from, to: state)
            return try await steps.store.step(row.id) ?? row
        } catch {
            throw ToolError(store: error)
        }
    }

    /// What the inbox says about `id`, without the step fallback.
    private func lookupInbox(_ id: CommandID, on account: any AccountOperations) async throws(ToolError) -> OperationLookupResult {
        do {
            return try await account.operation(id)
        } catch {
            throw ToolError(store: error)
        }
    }
}

/// A step the gateway stored or joined.
struct StoredStep: Sendable {
    /// The row.
    let row: AccessStepRow
    /// Whether a pending step of the same call was joined rather than a new one stored.
    let joined: Bool
}

/// What the gateway needs of a call that asks a file step.
struct FileStepCall: Sendable {
    /// The calling client.
    let client: ClientKey
    /// Its measured display name, which the step notice names.
    let clientName: String
    /// The resolved account's grant.
    let grant: AccessGrant
    /// The tool.
    let tool: ToolName
}

/// How following a step ended.
private enum StepFollowResult: Sendable {
    /// The step left `pending`, or the feed ended.
    case settled(AccessStepRow)
    /// A read failed.
    case failed(ToolError)
    /// The wait passed.
    case deadline
}
