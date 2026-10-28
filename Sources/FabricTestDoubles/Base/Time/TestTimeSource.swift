package import FabricTestTime

/// The manual time source under the name the tests of waves 0 to 13 use (backbone 3.7). The one implementation is
/// FabricTestTime's `ManualTimeSource`: `advance(by:order:)`, `sleepMachine(for:order:)` and `settle()` return once
/// the source's activity is quiescent, and `ManualClock.sleepers(atLeast:)` replaces the yield loop of
/// `waitForSleepers`.
package typealias TestTimeSource = ManualTimeSource
