import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricStore
import Foundation
import Synchronization

/// Daily quotas in memory: each (client, account, class) may be used `limit` times; a charge of several classes takes
/// all or none, as the store's does.
final class MemoryQuotas: DailyQuotaLedger {
    /// The uses by client, account and class.
    private let uses = Mutex<[QuotaKey: Int64]>([:])
    /// The limit every class gets in this double, by class.
    private let limits = Mutex<[AccessRateClass: Int64]>([:])

    /// Sets `rateClass`'s limit.
    func limit(_ rateClass: AccessRateClass, to limit: Int64) {
        limits.withLock { $0[rateClass] = limit }
    }

    /// The uses of `rateClass` by `client` on `account`.
    func used(_ rateClass: AccessRateClass, client: ClientKey, account: AccountKey) -> Int64 {
        uses.withLock { $0[QuotaKey(client: client, account: account, rateClass: rateClass)] ?? 0 }
    }

    /// Charges one use of each class with a daily quota, refused past a class's limit (its real daily quota when the
    /// test set none); nothing is charged when one is refused.
    func charge(_ classes: [AccessRateClass], client: ClientKey, account: AccountKey) async -> QuotaDecision {
        let limits = limits.withLock { $0 }
        let quoted = classes.filter { $0.dailyQuota != nil || limits[$0] != nil }
        return uses.withLock { table in
            for rateClass in quoted {
                let limit = limits[rateClass] ?? rateClass.dailyQuota ?? .max
                guard (table[QuotaKey(client: client, account: account, rateClass: rateClass)] ?? 0) < limit else {
                    return .refused(retryAfter: .seconds(3_600))
                }
            }
            for rateClass in quoted {
                table[QuotaKey(client: client, account: account, rateClass: rateClass), default: 0] += 1
            }
            return .charged(QuotaReceipt(client: client, account: account, classes: quoted, at: ServerInstant(milliseconds: 0)))
        }
    }

    /// Gives back one use of each class `receipt` charged.
    func refund(_ receipt: QuotaReceipt) async {
        uses.withLock { table in
            for rateClass in receipt.classes {
                table[QuotaKey(client: receipt.client, account: receipt.account, rateClass: rateClass), default: 0] -= 1
            }
        }
    }
}

/// One quota's key.
private struct QuotaKey: Hashable {
    /// The client.
    let client: ClientKey
    /// The account.
    let account: AccountKey
    /// The class.
    let rateClass: AccessRateClass
}

/// Request rows step 2 records, in order.
final class RecordingRequests: AccessRequestSink {
    /// The writes: a record or a touch.
    private let writes = Mutex<[RequestWrite]>([])

    /// The writes so far.
    var recorded: [RequestWrite] {
        writes.withLock { $0 }
    }

    /// The writes still to fail, in order: each record or touch takes the first, failing while it is `true`.
    private let failures = Mutex<[Bool]>([])

    /// Fails the next writes as `pattern` says, one entry per write (`true` fails it).
    func failNext(_ pattern: [Bool]) {
        failures.withLock { $0 = pattern }
    }

    /// Records a row, unless this write is to fail.
    @discardableResult
    func record(_ fields: AccessRequestFields, activationToken: [UInt8]) async -> Bool {
        writes.withLock { $0.append(.recorded(fields)) }
        return !nextFails()
    }

    /// Records a touch, unless this write is to fail.
    @discardableResult
    func touch(_ client: ClientKey) async -> Bool {
        writes.withLock { $0.append(.touched(client)) }
        return !nextFails()
    }

    /// Whether the write under way fails.
    private func nextFails() -> Bool {
        failures.withLock { $0.isEmpty ? false : $0.removeFirst() }
    }
}

/// One request write.
enum RequestWrite: Equatable {
    /// A row with these fields.
    case recorded(AccessRequestFields)
    /// A refresh of this client's row.
    case touched(ClientKey)
}

/// Activity rows step 16 records, in order.
final class RecordingCallActivity: ActivityRecorder {
    /// The rows.
    private let rows = Mutex<[CallActivity]>([])

    /// The rows so far.
    var recorded: [CallActivity] {
        rows.withLock { $0 }
    }

    /// The refusal writes, each one write's counts.
    private let refusalWrites = Mutex<[[RefusalCount]]>([])

    /// The refusal writes so far.
    var refusals: [[RefusalCount]] {
        refusalWrites.withLock { $0 }
    }

    /// Records one.
    func record(_ activity: CallActivity) async {
        rows.withLock { $0.append(activity) }
    }

    /// Records one write of refusal counts.
    func recordRefusals(_ refusals: [RefusalCount]) async {
        refusalWrites.withLock { $0.append(refusals) }
    }
}

extension AccessWorld {
    /// A measured client named `name`, signed, as the listener measures it.
    static func measured(_ name: String = "measured") -> MeasuredClient {
        MeasuredClient(
            code: .signed(team: TeamIdentifier("TESTTEAM01"), identifier: SigningIdentifier("app.fabric.test.\(name)")), kind: .commandLineAgent,
            displayName: .listed(name), executable: ExecutablePath("/usr/local/bin/\(name)"), bundlePath: nil,
            process: ProcessID(pid: 100, started: ProcessStart(seconds: 1, microseconds: 0)), warnings: [], steps: 0, steppedOverShell: false)
    }

    /// The peer of a measured client's connection `connection`.
    static func measuredPeer(_ client: MeasuredClient = AccessWorld.measured(), connection: Int = 1) -> PeerContext {
        PeerContext(
            principal: PeerMeasurement(principal: ClientMeasurement.measured(client)), mode: .standard,
            relay: try! RelayIdentity(bytes: Data(count: 16)), connection: connection)
    }
}

/// The measurement is the principal, as FabricPlatform's listener makes it (that module is not linked here).
extension ClientMeasurement: PeerPrincipal {}

/// Signals counted instead of posted.
final class CountingSignals: ProcessSignals {
    /// The posts.
    private let posts = Mutex<[ProcessSignal]>([])

    /// How many were posted.
    var count: Int {
        posts.withLock { $0.count }
    }

    /// Records the post.
    func post(_ signal: ProcessSignal) {
        posts.withLock { $0.append(signal) }
    }

    /// No signals from other processes.
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}
