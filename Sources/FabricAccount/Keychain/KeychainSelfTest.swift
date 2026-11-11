package import FabricCore
internal import FabricCrypto
internal import FabricStore
internal import Foundation

/// The cases of the opt-in `keychain` suite that must run inside the signed bundle, launched through
/// LaunchServices (`open -g -n -W Fabric.app --args --self-test keychain <case> <run> <result-file>`, EI 4.2, K13):
/// only such a process reads and writes the login keychain with the bundle's code identity.
///
/// Every case works on items under `app.fabric.test.<run>`, never on a real account's item, and writes one
/// `key=value` line per result to the result file for the test process to read. The app role dispatches here
/// (a request of PLAN W3.2 to the owner of the app role); no other code calls it.
///
/// | Case | Effect | Result keys |
/// |------|--------|-------------|
/// | `create` | adds a test item at watermark 0 | `outcome` |
/// | `read` | reads it with the background deadline (2 s); a dialog shows as `interactionRequired` | `outcome`, `milliseconds` |
/// | `mirror-latency` | reads the test item, then 50 watermark mirror writes | `outcome`, `p50Microseconds`, `p99Microseconds` |
/// | `cleanup` | deletes the test item | `outcome` |
package enum KeychainSelfTest {
    /// Runs the case named by `arguments` (`<case> <run> <result-file>`) and writes its result file. The custodian's
    /// deadlines run on `time` (the app's composition root passes the system clocks); the reported durations are
    /// `Stopwatch` readings, diagnostics that no decision reads (backbone 3.7).
    package static func run(_ arguments: [String], time: TimeSource) async -> SelfTestOutcome {
        guard arguments.count == 3, let selfCase = SelfTestCase(rawValue: arguments[0]),
            let account = try? AccountKey(testAccount)
        else {
            return .usage
        }
        let namespace = KeychainNamespace.testRun(arguments[1])
        let custodian = KeyCustodian(backend: SystemKeychain(), namespace: namespace, time: time)
        let lines = await perform(selfCase, account: account, custodian: custodian)
        do {
            try lines.joined(separator: "\n").write(to: URL(filePath: arguments[2]), atomically: true, encoding: .utf8)
            return .finished
        } catch {
            return .resultNotWritten
        }
    }

    /// The account key of every test item; its items live under the test namespace whatever it is.
    static let testAccount = "5e1f7e575e1f7e575e1f7e575e1f7e57"

    /// The fixed store ID of every test item.
    static let storeBytes: [UInt8] = Array(repeating: 0x5E, count: 16)

    /// Runs one case and returns its result lines.
    private static func perform(_ selfCase: SelfTestCase, account: AccountKey, custodian: KeyCustodian) async -> [String] {
        let item = custodian.namespace.sealingKeyItem(account)
        switch selfCase {
        case .create:
            guard let storeID = try? StoreID(bytes: storeBytes),
                let value = try? SealingItem(
                    storeID: storeID, keyMaterial: RandomBytes.secret(count: 32), watermark: .initial
                ).encoded()
            else {
                return ["outcome=invalidItem"]
            }
            let wait = await custodian.perform(on: item, account: account, deadline: .userInitiated) { $0.add(item, value: value) }
            return ["outcome=" + describe(wait)]
        case .read:
            let watch = Stopwatch.start()
            let read = await custodian.readSealingItem(account, deadline: .background)
            let elapsed = watch.elapsed()
            return ["outcome=" + describe(read), "milliseconds=\(elapsed.reported / .milliseconds(1))"]
        case .mirrorLatency:
            return await mirrorLatency(account: account, custodian: custodian)
        case .cleanup:
            let wait = await custodian.perform(on: item, account: account, deadline: .userInitiated) { $0.delete(item) }
            return ["outcome=" + describe(wait)]
        }
    }

    /// Fifty mirror writes of increasing watermarks, timed one by one. The item `create` added holds a random
    /// key, so it is read once first and the writes name the store by its ID and that key's check, as the
    /// mirror names its store.
    private static func mirrorLatency(account: AccountKey, custodian: KeyCustodian) async -> [String] {
        guard case .present(let item) = await custodian.readSealingItem(account, deadline: .background),
            item.storeID.bytes == storeBytes
        else {
            return ["outcome=invalidItem"]
        }
        let store = MirroredStore(storeID: item.storeID, keyCheck: KeyCheck.of(item))
        var micros: [Double] = []
        for value in 1...UInt64(50) {
            let watch = Stopwatch.start()
            do {
                _ = try await custodian.maintainer.recordWatermark(CustodyWatermark(value), for: account, store: store)
            } catch {
                return ["outcome=failed:\(error)"]
            }
            micros.append(watch.elapsed().reported / .microseconds(1))
        }
        let sorted = micros.sorted()
        let p50 = sorted.dropFirst(sorted.count / 2).first ?? 0
        let p99 = sorted.dropFirst(sorted.count * 99 / 100).first ?? 0
        return ["outcome=written", "p50Microseconds=\(p50)", "p99Microseconds=\(p99)"]
    }

    /// A status answer in a result line.
    private static func describe(_ wait: CallWait<KeychainStatus>) -> String {
        switch wait {
        case .answered(let status): "status:\(status)"
        case .deadlinePassed: "deadlinePassed"
        case .cancelled: "cancelled"
        }
    }

    /// A read answer in a result line.
    private static func describe(_ read: SealingItemRead) -> String {
        switch read {
        case .present(let item): "present:watermark=\(item.watermark)"
        case .absent: "absent"
        case .malformed: "malformed"
        case .unavailable(let reason): "unavailable:\(reason)"
        case .cancelled: "cancelled"
        }
    }
}

/// The cases of the self-test.
enum SelfTestCase: String {
    /// Add a test item.
    case create
    /// Read it.
    case read
    /// Time mirror writes.
    case mirrorLatency = "mirror-latency"
    /// Delete it.
    case cleanup
}

/// How a self-test run ended, as the process exit status the test reads besides the result file.
package enum SelfTestOutcome: Sendable, Equatable {
    /// The case ran and its result file is written.
    case finished
    /// The arguments did not name a case, a run and a result file.
    case usage
    /// The result file could not be written.
    case resultNotWritten

    /// The exit status (`EX_OK`, `EX_USAGE`, `EX_CANTCREAT`).
    package var exitStatus: Int32 {
        switch self {
        case .finished: 0
        case .usage: 64
        case .resultNotWritten: 73
        }
    }
}
