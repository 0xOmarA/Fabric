internal import FabricAccount
internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// The control line that stands for a lowered store budget (DC 16; PN 4.3, PN-S47): `evict` runs the account's
/// compaction job in the owner, with the budget, the kept newest events and the evictable rooms given, until the run
/// it starts has finished.
///
/// ```
/// {"cmd": "evict", "args": {"account": "…", "budgetBytes": 1, "keptNewestEvents": 20, "everyRoom": true}}
/// ```
extension HostController {
    /// Runs one compaction run under the lowered policy; answers the chunks committed and the rows they reported.
    func evict(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "evict")
        let budget: StoreBytes
        do {
            budget = try StoreBytes(try arguments.required(Int64.self, "budgetBytes", of: "evict"))
        } catch {
            throw .badRequest("evict budgetBytes is not negative")
        }
        let kept = try arguments.optional(Int64.self, "keptNewestEvents", of: "evict") ?? 5_000
        guard kept > 0 else {
            throw .badRequest("evict keptNewestEvents is positive")
        }
        let everyRoom = try arguments.optional(Bool.self, "everyRoom", of: "evict") ?? false
        let owner = try await owned(account, for: "evict")
        let parts = try await evictionParts(of: account)
        let policy = CompactionPolicy.standard.lowered(
            keptNewestEvents: Int(clamping: kept), evictableRooms: everyRoom ? .every : CompactionPolicy.standard.evictableRooms, budget: .fixed(budget))
        let job = AccountCompaction.job(
            account: parts.own.user, decryption: parts.decryption, clock: ObservedHomeserverClock(continuous: environment.time.source.continuous),
            checkpointer: WALCheckpointer(store: StoreLocation(root: environment.paths, account: account), profile: ConnectionProfile(.host)),
            policy: policy)
        var chunks = 0
        var rows = 0
        while true {
            let planning: JobChunkPlanning<CompactionPlan>
            do throws(StoreFailure) {
                planning = try await owner.readers.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }.value
            } catch {
                throw .hostFailure("the compaction could not plan: \(error)")
            }
            guard case .chunk(let plan) = planning else {
                break
            }
            let output: CompactionOutput
            do throws(JobFailure) {
                output = try await job.compute(plan)
            } catch {
                throw .hostFailure("the compaction could not compute: \(error)")
            }
            let outcome: JobOutcome
            do throws(StoreFailure) {
                outcome = try await owner.writer.write(.job(CompactionJob.name, TraceID.random()), context: commitContext) { txn throws(StoreFailure) in
                    try job.commit(output, in: &txn)
                }.value
            } catch {
                throw .hostFailure("the compaction could not commit: \(error)")
            }
            guard case .progressed(let processed) = outcome else {
                break
            }
            chunks += 1
            rows += processed
        }
        return ["chunks": .number(JSONNumber(chunks)), "rows": .number(JSONNumber(rows))]
    }

    /// The account's device and a decryption service over the owner's kinds, as the pagination line builds them.
    private func evictionParts(of account: AccountKey) async throws(ControlFailure) -> EvictionParts {
        let lookup: RegistryLookup
        do throws(RegistryFailure) {
            lookup = try await environment.registry.account(account)
        } catch {
            throw .hostFailure("the registry could not be read: \(error)")
        }
        guard case .found(let row) = lookup else {
            throw .hostFailure("the registry has no row for the account")
        }
        let owner = try await owned(account, for: "evict")
        let own = OwnDevice(user: row.userId, device: row.deviceId, account: account)
        let decryption = DecryptionService(
            device: own, creator: IntentCreator(kinds: owner.kinds),
            sources: DecryptionSources(
                events: StoredEncryptedEvents(), membership: HistoryVisibilityMembership(account: own.user), relevance: LedgerRelevance(),
                backup: KeyBackupStatus()))
        return EvictionParts(own: own, decryption: decryption)
    }
}

/// What the `evict` line builds its job from besides the lease.
private struct EvictionParts {
    /// The account's device.
    let own: OwnDevice
    /// EI's decryption service, whose eviction step the job calls.
    let decryption: DecryptionService
}
