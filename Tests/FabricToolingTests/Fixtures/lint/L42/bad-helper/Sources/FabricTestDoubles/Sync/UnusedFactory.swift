/// A factory no capability test reaches: its construction is never read.
package enum UnusedFactory {
    /// An engine.
    package static func engine() -> SendEngine {
        SendEngine()
    }
}
