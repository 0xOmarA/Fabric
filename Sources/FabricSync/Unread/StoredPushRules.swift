package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricPush
internal import Synchronization

/// One projection or live query's most recent decoding of `m.push_rules`.
/// Always read the bytes in the current transaction. A commit can be rolled
/// back or read out of order, and the defaults depend on the account.
package final class StoredPushRules: Sendable {
    private struct Entry: Sendable {
        let account: UserId
        let bytes: [UInt8]?
        let rules: PushRuleset
    }

    private let last = Mutex<Entry?>(nil)

    /// An empty decoder. Its lifetime belongs to the reader, not the process.
    package init() {}

    /// Reuse just the parse. Ignored users and room state belong to the current snapshot.
    package func rules(for account: UserId, bytes: [UInt8]?) -> PushRuleset {
        if let hit = last.withLock({ $0 }), hit.account == account, hit.bytes == bytes {
            return hit.rules
        }
        let rules = bytes.flatMap { try? RawJSON(bytes: $0).document().root }
            .flatMap { try? EventContentView($0) }
            .flatMap { try? PushRulesetDefinition.global(of: $0) }
            .map { PushRuleset($0, ownUserId: account) } ?? PushRuleset.specDefaults(for: account)
        last.withLock { $0 = Entry(account: account, bytes: bytes, rules: rules) }
        return rules
    }
}
