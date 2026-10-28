import FabricCore
import FabricJSON
import FabricTestHarness

extension SystemHost {
    /// The kinds of `account`'s intents that are still live (pending, awaiting observation or parked); settled rows
    /// a kind keeps for display are not live.
    func liveIntentKinds(of account: AccountKey) async throws -> [String] {
        try await probe("intents", account: account).member("intents").elements().compactMap { intent in
            guard let state = try? intent.decode(Int64.self, at: "state"), (1...3).contains(state) else {
                return nil
            }
            return try? intent.decode(String.self, at: "kind")
        }
    }
}
