package import FabricTestTime

/// The manual clock under the name the tests of waves 0 to 13 use (backbone 3.7). The one implementation is
/// FabricTestTime's `ManualClock`, whose `advance` wakes sleepers one at a time in deadline order and awaits quiescence
/// after each; this name stays so those tests migrate without a rename.
package typealias TestClock = ManualClock

/// One of the two clocks of a `TestTimeSource`, under its earlier name.
package typealias TestClockKind = ManualClockKind
