package import FabricCore
internal import FabricJSON
package import FabricRuntime
internal import FabricStore
package import FabricWork
internal import os
internal import Synchronization

/// Carries out plans, query submissions and cancellations (agent access 6.3, 4.2 rules 2 to 6). Every command an agent
/// makes goes through it, so the class that counts is always the payload's, never the tool's, and nothing reaches
/// the inbox before the checks pass.
///
/// A plan: resolve the payload's class (a sender-dependent class with one store read), refuse it unless it is one of
/// the tool's classes, the grant admits it without a step and the user consented to it (a class that needs a step,
/// and a `.cancellation` value, are refused in any plan, as `internal_fault` with nothing stored or submitted); take
/// the extra charges; name the command (`client_request_id` or the line) and digest the arguments; answer an existing
/// command of that name with its report when its digest matches, else `request_id_conflict`; write the
/// `access_operation` row, then submit with the `.agentAccess` origin (a name the inbox already holds is checked
/// against the record there, as a lookup would have); then, once the call's activity assertion has ended, follow the
/// status on the account's change feed up to `wait_seconds`, turning each measured `running` status into the call's
/// progress (7.3) with no tool code.
///
/// The consent check is defence in depth: no grant that holds a tool lacks consent to the tool's own classes, so in
/// practice the tool-class check refuses a payload of an unconsented class first.
///
/// The cancel route (4.2 rule 5) runs none of the class checks and needs no step: for the caller's own operation it
/// submits `work.withdrawCommand` while the command is only in the inbox, the kind's cancel value once it is imported,
/// or answers `not_cancellable`; a finished operation is answered unchanged and another client's is
/// `operation_not_found`.
package struct CommandGateway: Sendable {
    /// Each account's command side.
    let operations: any OperationsSource
    /// The `access_operation` index.
    let index: any OperationIndex
    /// The accounts' keys.
    let keys: any AccessKeySource
    /// The rate buckets, for the extra charges.
    let limiter: AccessRateLimiter
    /// The clock the follow-up's bound runs on.
    let time: TimeSource
    /// The kinds' cancel values.
    let cancels: CancelValues
    /// The Fabric-side steps (4.7).
    let steps: StepServices
    /// The daily quotas, persisted (12.1).
    let quotas: any DailyQuotaLedger
    /// The accounts' reads, for the outcomes it rebuilds (5.3).
    let reads: any AccountReadSource
    /// Where a newly stored step's `fab1.a.step` notice goes (2.7, 4.7), whatever background delivery says.
    let notices: any AgentAccessNotices
    /// The query submissions made once per key that may still be running (6.4: one history fill per gap).
    let onceSubmissions = OnceSubmissions()

    /// A gateway.
    package init(
        operations: any OperationsSource, index: any OperationIndex, keys: any AccessKeySource, limiter: AccessRateLimiter, time: TimeSource,
        cancels: CancelValues, steps: StepServices, quotas: any DailyQuotaLedger, reads: any AccountReadSource, notices: any AgentAccessNotices
    ) {
        self.notices = notices
        self.reads = reads
        self.quotas = quotas
        self.operations = operations
        self.index = index
        self.keys = keys
        self.limiter = limiter
        self.time = time
        self.cancels = cancels
        self.steps = steps
    }

    /// Step 14 for a `.submit` plan, up to the submission: checks, names, records and submits `prepared`, answering the
    /// command to follow. The follow-up is a separate step (`follow(_:)`) so the call's activity assertion ends before
    /// it waits (5.9 step 12, 12.2).
    ///
    /// A name another call already used is answered with its operation only when its origin (client, tool and digest)
    /// is this call's own, else `request_id_conflict`. That holds for a call that races another with the same name
    /// too: when both read the name as unknown, the inbox keeps the first and answers the second `alreadyPresent`, and
    /// the second is then checked against the record the first wrote, so a second, different request is never
    /// reported as the first one's success (6.3).
    ///
    /// A `client_request_id` whose earlier call stored a Fabric-side step names that step's operation too (4.7): the
    /// step's command is named from the step, whose id derives from the request ID, so a retry whose plan now submits
    /// with no step (the step's command made the chat the step asked about) joins that operation instead of acting a
    /// second time.
    func submit(_ prepared: PreparedCommand, charges: [AccessRateClass], call: CommandCall) async throws(ToolError) -> StartedCommand {
        let account = try await operations.operations(for: call.grant.account)
        try await checkPlanClass(prepared, call: call, account: account)
        let keys = try await keys.keys(for: call.grant.account)
        let id = try CommandIdentity.command(for: call.identity, client: call.client, account: call.grant.account, tool: call.tool, key: keys.command)
        let origin = try origin(of: call)
        switch try await lookup(id, on: account) {
        case .found(let existing):
            return try Self.joining(existing, origin: origin, on: account, follow: call.followUp)
        case .unknown:
            break
        }
        if case .request(let request) = call.identity, let stepped = try await requestStep(request, call: call, origin: origin, on: account, keys: keys) {
            return stepped
        }
        let charged = try await charge(charges, call: call)
        let command = Command(
            id: id, kind: prepared.kind, payloadVersion: prepared.payloadVersion, lane: prepared.lane, origin: .agentAccess(origin),
            payload: prepared.payload, trace: TraceID.random())
        do throws(ToolError) {
            try await record(id, call: call)
        } catch {
            await quotas.refund(charged)
            throw error
        }
        let receipt: CommandReceipt
        do {
            receipt = try await account.submit(command)
        } catch {
            await quotas.refund(charged)
            throw ToolError(submitting: error)
        }
        switch receipt.placement {
        case .appended:
            let submitted = OperationRecord(command: id, kind: prepared.kind, origin: .agentAccess(origin), payload: prepared.payload, status: .queued)
            return StartedCommand(record: submitted, account: account, followUp: call.followUp)
        case .alreadyPresent:
            await quotas.refund(charged)
            return try await raced(id, origin: origin, on: account, follow: call.followUp)
        }
    }

    /// The operation the call's `client_request_id` already names (6.3, 4.7), for a retry whose plan no longer acts
    /// because the first call's effect landed (the plan answered `alreadyDone`, or refused with a domain failure such
    /// as `no_pending_invite`): the command of the request ID's own name, or else the operation of the Fabric-side step
    /// the first call stored, whose id is derived from the request ID and whose command from the step id
    /// (`StepSealer`), the step's own state while its command is not in the inbox. That operation is followed and
    /// reported when its origin is the call's own, else `request_id_conflict`; `nil` when the call names no request
    /// (its line or a file step names it) or no earlier call of it made either, so the plan's own answer stands.
    func existing(_ call: CommandCall) async throws(ToolError) -> StartedCommand? {
        guard case .request(let request) = call.identity else {
            return nil
        }
        let account = try await operations.operations(for: call.grant.account)
        let keys = try await keys.keys(for: call.grant.account)
        let origin = try origin(of: call)
        if let command = try await requestCommand(request, call: call, origin: origin, on: account, keys: keys) {
            return command
        }
        return try await requestStep(request, call: call, origin: origin, on: account, keys: keys)
    }

    /// The command the call's `client_request_id` names itself (6.3), for a call whose plan asks a Fabric-side step
    /// (4.7): an earlier call of the request that submitted with no step (the user turned an "Ask before" option on
    /// since) made it, and the retry joins it, its origin the call's own, else `request_id_conflict`, instead of storing
    /// a step whose Allow would act a second time. `nil` when the call names no request or no command holds its name.
    func requestCommand(_ call: CommandCall) async throws(ToolError) -> StartedCommand? {
        guard case .request(let request) = call.identity else {
            return nil
        }
        let account = try await operations.operations(for: call.grant.account)
        let keys = try await keys.keys(for: call.grant.account)
        return try await requestCommand(request, call: call, origin: try origin(of: call), on: account, keys: keys)
    }

    /// The command of `request`'s own name, joined when its origin is `origin`.
    private func requestCommand(
        _ request: ClientRequestID, call: CommandCall, origin: AgentAccessOrigin, on account: any AccountOperations, keys: AccountAccessKeys
    ) async throws(ToolError) -> StartedCommand? {
        let id = try CommandIdentity.command(for: .request(request), client: call.client, account: call.grant.account, tool: call.tool, key: keys.command)
        switch try await lookup(id, on: account) {
        case .found(let existing):
            return try Self.joining(existing, origin: origin, on: account, follow: call.followUp)
        case .unknown:
            return nil
        }
    }

    /// The operation of the Fabric-side step an earlier call named by `request` stored (4.7: its id derived from the
    /// request ID, its command from the step id, so a retry finds it whatever its own plan answers): its command's
    /// record once the inbox holds it, else the step's own state (`stepOperation`). The same request ID with other
    /// arguments is `request_id_conflict`, as `storeStep` answers it; a step whose body no longer opens is
    /// `operation_not_found`, as `get_operation` answers its handle. `nil` when no step holds the derived id.
    private func requestStep(
        _ request: ClientRequestID, call: CommandCall, origin: AgentAccessOrigin, on account: any AccountOperations, keys: AccountAccessKeys
    ) async throws(ToolError) -> StartedCommand? {
        let id = try StepSealer.derivedStep(.request(request), client: call.client, account: call.grant.account, tool: call.tool, keys: keys)
        guard let row = try await storedStep(id) else {
            return nil
        }
        guard row.client == call.client, row.tool == origin.tool, row.arguments == call.digest else {
            throw .requestIdConflict
        }
        guard let record = try await stepOperation(row.command, on: account) else {
            throw .operationNotFound
        }
        return try Self.joining(record, origin: origin, on: account, follow: call.followUp)
    }

    /// The charges of a new command, taken only once the lookup found no command of its name, so a retried or replayed
    /// call that joins its operation is never charged again (12.1): the extra charges' buckets (step 14), then the
    /// daily quotas of the tool's class and of each extra charge on the resolved account together (step 5's quota,
    /// charged once the account is known), persisted so a restart resets none. When one is refused nothing is
    /// submitted (5.4), so no daily quota is charged; the receipt gives the quotas back when the command is then not
    /// submitted.
    func charge(_ charges: [AccessRateClass], call: CommandCall) async throws(ToolError) -> QuotaReceipt {
        for charge in charges {
            if case .refused(let delay) = await limiter.take(charge, for: call.client) {
                throw .rateLimited(retryAfter: delay)
            }
        }
        switch await quotas.charge([call.rate] + charges, client: call.client, account: call.grant.account) {
        case .charged(let receipt): return receipt
        case .refused(let delay): throw .rateLimited(retryAfter: delay)
        }
    }

    /// Follows `started` on its account's change feed until its status is final or needs the user, or its wait passes
    /// on the injected clock; never polls (6.3). Each measured `running` status it reads goes to the call's progress
    /// (7.3). It holds no activity assertion: it is a wait.
    func follow(_ started: StartedCommand) async throws(ToolError) -> OperationRecord {
        try await follow(started.record, on: started.account, as: started.followUp)
    }

    /// A command another call submitted under this call's name between this call's lookup and its submission: the
    /// record that call wrote decides, as a lookup that had found it would have. A name the inbox holds but committed
    /// data does not show yet (the row imported and its intent not yet committed) cannot be checked now, so it is
    /// `busy`; the retry, under the same name, finds the record and is checked then.
    private func raced(_ id: CommandID, origin: AgentAccessOrigin, on account: any AccountOperations, follow: FollowUp) async throws(ToolError) -> StartedCommand {
        switch try await lookup(id, on: account) {
        case .found(let existing):
            return try Self.joining(existing, origin: origin, on: account, follow: follow)
        case .unknown:
            throw .busy(retryAfter: .seconds(1))
        }
    }

    /// The existing operation `existing` when its origin is the call's own, else `request_id_conflict` (6.3).
    private static func joining(
        _ existing: OperationRecord, origin: AgentAccessOrigin, on account: any AccountOperations, follow: FollowUp
    ) throws(ToolError) -> StartedCommand {
        guard existing.origin == .agentAccess(origin) else {
            throw .requestIdConflict
        }
        return StartedCommand(record: existing, account: account, followUp: follow)
    }

    /// A query body's submission (4.2 rule 6, step 13): a `local` value must be of a kind registered `.localOnly` and
    /// resolve to `read`; a `raised` value must resolve to exactly the raising rule's class, which the grant admits
    /// without a step and consented to. Anything else is `internal_fault` with nothing submitted. The command is named
    /// at random and carries the call's origin.
    func submitFromQuery(_ prepared: PreparedCommand, rule: QuerySubmissionRule, call: QuerySubmissionCall) async throws(ToolError) -> CommandID {
        let account = try await operations.operations(for: call.grant.account)
        return try await submitQuery(prepared, rule: rule, call: call, on: account).command
    }

    /// Query submissions made once per key (6.4: `read_messages` submits one `sync.fillHistory` per gap): each of
    /// `submissions` is submitted as `submitFromQuery(_:rule:call:)` submits it unless the command this process last
    /// submitted under its key on the call's account is still running, which it joins instead; then every one of them
    /// is followed on the account's change feed until it ends or `wait` of the injected clock passes, all within that
    /// one wait and outside the call's activity assertion `assertion` (a wait, 12.2). Answers whether every one ended
    /// within it. A command the account no longer names, or one that ended,
    /// leaves its key free for the next submission; two calls racing on a key may each submit one, which the owner's
    /// pagination controller joins (it keeps one request per room and direction).
    func submitOnceFromQuery(
        _ submissions: [OnceSubmission], rule: QuerySubmissionRule, call: QuerySubmissionCall, wait: Duration, progress: CallProgress,
        outside assertion: CallAssertion
    ) async throws(ToolError) -> Bool {
        let account = try await operations.operations(for: call.grant.account)
        var records: [OperationRecord] = []
        for submission in submissions {
            let key = OnceSubmissions.Key(account: call.grant.account, value: submission.key)
            if let running = onceSubmissions.command(for: key), case .found(let record) = try await lookup(running, on: account), !record.status.settles {
                records.append(record)
                continue
            }
            let record = try await submitQuery(submission.prepared, rule: rule, call: call, on: account)
            onceSubmissions.record(record.command, for: key)
            records.append(record)
        }
        let time = time
        return try await assertion.outside { () async throws(ToolError) -> Bool in
            let deadline = time.continuousNow.advanced(by: wait)
            var ended = true
            for record in records {
                let left = time.continuousNow.duration(to: deadline)
                let followed = try await follow(record, on: account, as: FollowUp(wait: max(left, .zero), progress: progress))
                ended = ended && followed.status.settles
            }
            return ended
        }
    }

    /// Checks and submits one query body's value on `account`, answering it as queued.
    private func submitQuery(
        _ prepared: PreparedCommand, rule: QuerySubmissionRule, call: QuerySubmissionCall, on account: any AccountOperations
    ) async throws(ToolError) -> OperationRecord {
        let resolved = try await resolvedClass(of: prepared, under: call.grant, on: account)
        switch rule {
        case .local:
            guard prepared.submission == .localOnly, resolved == .read else {
                throw Self.refusal("a local submission was not a local-only read")
            }
        case .raised(let actionClass):
            guard resolved == actionClass, call.grant.admitsWithoutStep(actionClass) else {
                throw Self.refusal("a raised submission acted outside its raising rule's class")
            }
        }
        let id = CommandID.random()
        let origin = AgentAccessOrigin(client: call.client, tool: try Self.tag(call.tool), arguments: call.digest)
        let command = Command(
            id: id, kind: prepared.kind, payloadVersion: prepared.payloadVersion, lane: prepared.lane, origin: .agentAccess(origin),
            payload: prepared.payload, trace: TraceID.random())
        do {
            _ = try await account.submit(command)
        } catch {
            throw ToolError(submitting: error)
        }
        return OperationRecord(command: id, kind: prepared.kind, origin: .agentAccess(origin), payload: prepared.payload, status: .queued)
    }

    /// The cancel route (4.2 rule 5, 7.3): no class check and no step. The operation must be the caller's own. An
    /// operation still waiting for its Fabric-side step has its step withdrawn, so a later Allow submits nothing.
    ///
    /// A command still in the inbox is withdrawn with `work.withdrawCommand`, and the route follows it until the owner
    /// imported one of the two (at most `cancelImportWait`): the owner may have imported the operation before the
    /// withdrawal, which then removes nothing, so an operation that reads imported afterwards is cancelled as an imported
    /// one, never answered as if the withdrawal had worked.
    ///
    /// An imported operation's cancel value is a command of its own, which the account's owner imports: the route
    /// follows it until it is imported (at most `cancelImportWait`), and a cancel whose import declined, because the
    /// operation may already have taken effect (a message that may have been delivered), is `declined`, never the
    /// operation's report as if the cancel had worked. A cancel whose import met a request of the operation on the wire
    /// (`mayRetry`), nothing having left before, is asked again, at most `cancelRounds` times in all, each waiting for the
    /// owner's import; one that meets a request every time is `declined`. A cancel the owner has not imported within the
    /// wait answers the operation's report as committed data shows it, still running.
    func cancel(_ id: CommandID, account key: AccountKey, client: ClientKey, tool: ToolName) async throws(ToolError) -> GatewayCancel {
        let account = try await operations.operations(for: key)
        if case .unknown = try await lookup(id, on: account), try await withdrawStep(id, client: client),
            let withdrawn = try await stepOperation(id, on: account), withdrawn.belongs(to: client)
        {
            return .record(withdrawn)
        }
        guard case .found(var record) = try await lookup(id, on: account), record.belongs(to: client) else {
            throw .operationNotFound
        }
        let origin = AgentAccessOrigin(client: client, tool: try Self.tag(tool), arguments: try CommandIdentity.digest(of: .object(["operation": .string(OperationHandle(id).text)])))
        if case .queued = record.status {
            guard let version = try? PayloadVersionRange(WithdrawCommand.payloadVersions).current else {
                throw .internalFault(FaultReference.logged("the withdrawal declares no usable payload version"))
            }
            let withdrawal = WithdrawCommand(target: id)
            try await submit(
                PreparedCommand(
                    kind: WithdrawCommand.kind, payloadVersion: version, lane: .independent, payload: withdrawal.jsonValue(),
                    actionClass: withdrawal.actionClass, submission: WithdrawCommand.submission, consent: .agentSubmits),
                origin: origin, on: account)
            record = try await follow(
                record, on: account, as: FollowUp(wait: Self.cancelImportWait, progress: CallProgress(reporter: nil)),
                until: { status in
                    if case .queued = status { false } else { true }
                })
        }
        switch record.status {
        case .queued, .succeeded, .failed, .cancelled:
            return .record(record)
        case .running, .waiting, .needsUser:
            break
        }
        guard let payload = record.payload, let cancelValue = cancels.cancelValue(of: record.kind, operation: id, payload: payload) else {
            throw .notCancellable
        }
        for round in 1...Self.cancelRounds {
            let submitted = try await submit(cancelValue, origin: origin, on: account)
            let cancel = OperationRecord(
                command: submitted.id, kind: submitted.kind, origin: submitted.origin, payload: cancelValue.payload, status: .queued)
            let followed = try await follow(cancel, on: account, as: FollowUp(wait: Self.cancelImportWait, progress: CallProgress(reporter: nil)))
            guard case .failed(let failure) = followed.status else {
                break
            }
            // The import met a request of the operation on the wire, nothing of it having left before: ask again, as a
            // new cancel the owner imports after that request ended.
            if case .registered(let reason) = failure, reason.retry == .mayRetry, round < Self.cancelRounds {
                continue
            }
            // The cancel removed nothing: an operation that has ended answers its own report, one still going on is
            // declined, never answered as if the cancel had worked.
            let now = try await current(record, on: account)
            return now.status.isTerminal ? .record(now) : .declined
        }
        return .record(try await current(record, on: account))
    }

    /// Submits `value` as a new command of the cancel route under `origin`.
    @discardableResult
    private func submit(_ value: PreparedCommand, origin: AgentAccessOrigin, on account: any AccountOperations) async throws(ToolError) -> Command {
        let command = Command(
            id: CommandID.random(), kind: value.kind, payloadVersion: value.payloadVersion, lane: value.lane,
            origin: .agentAccess(origin), payload: value.payload, trace: TraceID.random())
        do {
            _ = try await account.submit(command)
        } catch {
            throw ToolError(submitting: error)
        }
        return command
    }

    /// How many cancels the route submits for one call while each meets a request of the operation on the wire.
    static let cancelRounds = 3

    /// How long the cancel route waits for the owner to import an imported operation's cancel: the owner imports its
    /// inbox as soon as a row lands, so this bounds only an owner that is starting or handing over.
    static let cancelImportWait: Duration = .seconds(10)

    /// The caller's own operation `id` on `account`, as committed data shows it now; another client's, or one nothing
    /// names, is `operation_not_found`.
    func operation(_ id: CommandID, account key: AccountKey, client: ClientKey) async throws(ToolError) -> OperationRecord {
        let account = try await operations.operations(for: key)
        switch try await lookup(id, on: account) {
        case .found(let record) where record.belongs(to: client):
            return record
        case .found:
            throw .operationNotFound
        case .unknown:
            guard let record = try await stepOperation(id, on: account), record.belongs(to: client) else {
                throw .operationNotFound
            }
            return record
        }
    }

    /// The plan checks of 4.2 rules 1 to 3: the payload's class is the tool's, the grant admits it without a step and
    /// the user consented to it; a `.cancellation` value is refused.
    private func checkPlanClass(_ prepared: PreparedCommand, call: CommandCall, account: any AccountOperations) async throws(ToolError) {
        let resolved = try await resolvedClass(of: prepared, under: call.grant, on: account)
        guard call.classes.contains(resolved) else {
            throw Self.refusal("a plan's payload acts in a class its tool does not declare")
        }
        // Defence in depth: a call acts under a grant that holds its tool, and holding needs consent to every class
        // the tool declares (5.5), so a class that passed the check above is already consented. A payload of an
        // unconsented class is refused by the tool-class check first; this guard keeps the rule if that ever changes.
        guard call.grant.consentedClasses.contains(resolved) else {
            throw Self.refusal("a plan's payload acts in a class the grant has not consented to")
        }
        switch ScopeAdmission.admission(of: resolved, at: call.grant.scope) {
        case .admitted: break
        case .admittedWithFabricStep: throw Self.refusal("a plan submits a payload whose class needs a Fabric-side step")
        case .refused: throw Self.refusal("a plan's payload acts in a class the grant's scope refuses")
        }
    }

    /// The class `prepared` acts in: its own, or a sender-dependent class resolved with one store read (an unknown
    /// sender is someone else); a `.cancellation` value is refused outside the cancel route.
    func resolvedClass(of prepared: PreparedCommand, under grant: AccessGrant, on account: any AccountOperations) async throws(ToolError) -> ActionClass {
        switch prepared.actionClass {
        case .is(let actionClass):
            return actionClass
        case .bySender(let rule):
            let sender: EventSender
            do {
                sender = try await account.sender(of: rule.event, in: rule.room)
            } catch {
                throw ToolError(store: error)
            }
            return sender == .user(grant.user) ? rule.own : rule.others
        case .cancellation:
            throw Self.refusal("a cancellation value was planned outside the cancel route")
        }
    }

    /// Follows `record` on the account's change feed until its status ends the follow (by default, final or needs the
    /// user), or the follow-up's wait passes on the injected clock; never polls (6.3). Every status read on the way that is a measured `running`
    /// one is offered to the call's progress, paced by `ProgressPacing` (7.3).
    private func follow(
        _ record: OperationRecord, on account: any AccountOperations, as followUp: FollowUp,
        until ends: @escaping @Sendable (KindStatus) -> Bool = { $0.settles }
    ) async throws(ToolError) -> OperationRecord {
        let wait = followUp.wait
        guard wait > .zero else {
            return try await current(record, on: account)
        }
        let time = time
        let progress = followUp.progress
        let followed = await withTrackedTaskGroup(in: time.activity, of: FollowResult.self) { group in
            group.addTask("access.follow.changes") {
                var changes = account.changes().makeAsyncIterator()
                var latest = record
                var pacing = ProgressPacing()
                while true {
                    switch await Self.read(latest, on: account) {
                    case .failure(let error): return .failed(error)
                    case .success(let read):
                        latest = read
                        if ends(read.status) {
                            return .settled(read)
                        }
                        if let step = pacing.admit(read.status, at: time.continuousNow) {
                            await progress.report(progress: step.done, total: step.total, message: nil)
                        }
                    }
                    guard await changes.next() != nil else {
                        return .settled(latest)
                    }
                }
            }
            group.addTask("access.follow.deadline") {
                try? await time.continuous.sleep(for: wait)
                return .deadline
            }
            let first = await group.next() ?? .deadline
            group.cancelAll()
            return first
        }
        switch followed {
        case .settled(let read): return read
        case .failed(let error): throw error
        case .deadline: return try await current(record, on: account)
        }
    }

    /// The record as committed data shows it now.
    private func current(_ record: OperationRecord, on account: any AccountOperations) async throws(ToolError) -> OperationRecord {
        try await Self.read(record, on: account).get()
    }

    /// Reads `record` again; a command that reads unknown right after its submission is still queued (its inbox row
    /// may already have been imported and the intent not yet committed).
    private static func read(_ record: OperationRecord, on account: any AccountOperations) async -> Result<OperationRecord, ToolError> {
        do {
            switch try await account.operation(record.command) {
            case .found(let found): return .success(found)
            case .unknown: return .success(record)
            }
        } catch {
            return .failure(ToolError(store: error))
        }
    }

    /// What committed data says about `id`.
    func lookup(_ id: CommandID, on account: any AccountOperations) async throws(ToolError) -> OperationLookupResult {
        do {
            return try await account.operation(id)
        } catch {
            throw ToolError(store: error)
        }
    }

    /// Writes the `access_operation` row before the command is submitted (records, then submit).
    private func record(_ id: CommandID, call: CommandCall) async throws(ToolError) {
        let entry = AccessOperationEntry(command: id, account: call.grant.account, tool: try Self.tag(call.tool))
        do {
            try await index.record(entry)
        } catch {
            throw ToolError(store: error)
        }
    }

    /// The `.agentAccess` origin of a call.
    private func origin(of call: CommandCall) throws(ToolError) -> AgentAccessOrigin {
        AgentAccessOrigin(client: call.client, tool: try Self.tag(call.tool), arguments: call.digest)
    }

    /// A tool's wire name as an origin's tag.
    static func tag(_ tool: ToolName) throws(ToolError) -> CommandTag {
        do {
            return try CommandTag(tool.rawValue)
        } catch {
            throw .internalFault(FaultReference.logged("a tool name is not a command tag"))
        }
    }

    /// A refused payload: a broken declaration, logged as a fault, answered `internal_fault` (4.2 rule 2).
    static func refusal(_ what: StaticString) -> ToolError {
        .internalFault(FaultReference.logged(what))
    }
}

/// What the gateway needs of a command call.
struct CommandCall: Sendable {
    /// The calling client.
    let client: ClientKey
    /// Its measured display name, which a step notice names (4.7).
    let clientName: String
    /// The resolved account's grant.
    let grant: AccessGrant
    /// The tool.
    let tool: ToolName
    /// The tool's own class and `alsoActsIn`.
    let classes: Set<ActionClass>
    /// The tool's rate class, whose daily quota a submission charges (12.1).
    let rate: AccessRateClass
    /// The digest of the decoded input.
    let digest: ArgumentDigest
    /// What names the command.
    let identity: CallIdentity
    /// How the follow-up waits and where its progress goes.
    let followUp: FollowUp
}

/// How a command's follow-up runs: how long it may wait, and where the progress it reads goes (6.3, 7.3).
struct FollowUp: Sendable {
    /// How long the follow-up may wait (`wait_seconds`, bounded by the tool's deadline).
    let wait: Duration
    /// The call's progress: the request's reporter when it carried `_meta.progressToken`, otherwise nothing.
    let progress: CallProgress
}

/// A command the gateway submitted, or the operation a retry joined, not yet followed: the follow-up runs after the
/// call's activity assertion ends (5.9 step 12, 12.2).
struct StartedCommand: Sendable {
    /// The command as the submission or the lookup left it.
    let record: OperationRecord
    /// Its account's command side, whose change feed the follow-up waits on.
    let account: any AccountOperations
    /// How the follow-up waits and where its progress goes.
    let followUp: FollowUp
}

/// Which measured statuses a follow-up sends as progress (agent access 7.3): `progress` strictly increases, and one
/// request gets at most one notification per `interval` on the injected continuous clock. A status read inside the
/// interval is dropped rather than held, because the next commit's reading or the final report carries it on.
struct ProgressPacing: Sendable {
    /// The shortest gap between two progress notifications of one request (7.3).
    static let interval: Duration = .milliseconds(500)

    /// The last progress sent and when, absent before the first.
    private var last: SentProgress?

    /// The progress to send for `status`, read at `now`: a measured `running` status whose `done` is beyond the last
    /// sent and at least `interval` after it; `nil` for any other status or reading.
    mutating func admit(_ status: KindStatus, at now: ContinuousClock.Instant) -> MeasuredProgress? {
        guard case .running(.measured(let done, let total)) = status else {
            return nil
        }
        if let last {
            guard done > last.progress.done, last.at.duration(to: now) >= Self.interval else {
                return nil
            }
        }
        let step = MeasuredProgress(done: done, total: total)
        last = SentProgress(progress: step, at: now)
        return step
    }
}

/// A measured `running` status's figures, as a progress notification carries them.
struct MeasuredProgress: Sendable, Hashable {
    /// The units done.
    let done: Int64
    /// The units in all.
    let total: Int64
}

/// A progress notification a follow-up sent.
private struct SentProgress: Sendable {
    /// What it said.
    let progress: MeasuredProgress
    /// When, on the injected continuous clock.
    let at: ContinuousClock.Instant
}

/// What the gateway needs of a query body's submission.
struct QuerySubmissionCall: Sendable {
    /// The calling client.
    let client: ClientKey
    /// The resolved account's grant.
    let grant: AccessGrant
    /// The tool.
    let tool: ToolName
    /// The digest of the decoded input.
    let digest: ArgumentDigest
}

/// Which query submission a value came through (4.2 rule 6).
enum QuerySubmissionRule: Sendable, Hashable {
    /// `QueryContext.local`.
    case local
    /// `QueryContext.raised`, under a raising rule of this class.
    case raised(ActionClass)
}

/// How a follow-up ended.
private enum FollowResult: Sendable {
    /// The status settled.
    case settled(OperationRecord)
    /// A read failed.
    case failed(ToolError)
    /// `wait_seconds` passed.
    case deadline
}

/// Whom an operation belongs to.
extension OperationRecord {
    /// Whether the command's origin names `client`.
    func belongs(to client: ClientKey) -> Bool {
        guard case .agentAccess(let origin) = origin else {
            return false
        }
        return origin.client == client
    }
}

/// When a follow-up stops.
extension KindStatus {
    /// Whether a follow-up stops here: a final status, or one that waits for the user, which an answer in the app
    /// moves on and a model learns from the report.
    var settles: Bool {
        switch self {
        case .succeeded, .failed, .cancelled, .needsUser: true
        case .queued, .running, .waiting: false
        }
    }
}

/// One query submission made once per key (6.4).
struct OnceSubmission: Sendable {
    /// What names it among the account's submissions: one per gap for a history fill.
    let key: String
    /// The value.
    let prepared: PreparedCommand
}

/// The commands the gateway submitted once per key, by account and key, that may still be running: the newest
/// `capacity` of them, so keys no call reads again never grow it.
final class OnceSubmissions: Sendable {
    /// An account's key.
    struct Key: Hashable, Sendable {
        /// The account.
        let account: AccountKey
        /// The key.
        let value: String
    }

    /// The most keys kept.
    static let capacity = 64

    /// The commands by key, and the keys oldest first.
    private let state = Mutex<(commands: [Key: CommandID], order: [Key])>(([:], []))

    /// The command last submitted under `key`.
    func command(for key: Key) -> CommandID? {
        state.withLock { $0.commands[key] }
    }

    /// Records `command` as the one submitted under `key`, forgetting the oldest key past the capacity.
    func record(_ command: CommandID, for key: Key) {
        state.withLock { state in
            if state.commands.updateValue(command, forKey: key) == nil {
                state.order.append(key)
            }
            while state.order.count > Self.capacity {
                state.commands[state.order.removeFirst()] = nil
            }
        }
    }
}

/// What the cancel route did (`CommandGateway.cancel`).
enum GatewayCancel: Sendable {
    /// The operation as committed data shows it after the cancel: cancelled, finished, or (a cancel not yet imported,
    /// or a withdrawal the owner will import) as it was.
    case record(OperationRecord)
    /// The owner's import of the cancel declined it: the operation may already have taken effect, and it goes on.
    case declined
}
