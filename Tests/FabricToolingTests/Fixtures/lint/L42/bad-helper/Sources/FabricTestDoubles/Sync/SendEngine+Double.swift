/// A factory the doubles add to the production engine: reached wherever a test names the engine.
extension SendEngine {
    /// An engine for a double.
    package static func double() -> SendEngine {
        SendEngine()
    }
}

/// A recorder of the doubles: the ledger it builds is a value the allowlist lets the doubles build.
package final class LedgerRecorder {
    /// The ledger.
    package let ledger = Ledger()

    /// A recorder.
    package init() {}
}
