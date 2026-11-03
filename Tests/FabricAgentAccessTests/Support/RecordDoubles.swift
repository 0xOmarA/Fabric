import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import Foundation
import Synchronization

/// Daily quotas in memory: each (client, account, class) may be used `limit` times, counting every charge.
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

    /// Charges one use, refused past the class's limit (its real daily quota when the test set none).
    func charge(_ rateClass: AccessRateClass, client: ClientKey, account: AccountKey) async -> RateDecision {
        let limit = limits.withLock { $0[rateClass] } ?? rateClass.dailyQuota ?? .max
        return uses.withLock { table in
            let key = QuotaKey(client: client, account: account, rateClass: rateClass)
            guard (table[key] ?? 0) < limit else {
                return .refused(retryAfter: .seconds(3_600))
            }
            table[key, default: 0] += 1
            return .granted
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

    /// Records a row.
    func record(_ fields: AccessRequestFields, activationToken: [UInt8]) async {
        writes.withLock { $0.append(.recorded(fields)) }
    }

    /// Records a touch.
    func touch(_ client: ClientKey) async {
        writes.withLock { $0.append(.touched(client)) }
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

    /// Records one.
    func record(_ activity: CallActivity) async {
        rows.withLock { $0.append(activity) }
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
