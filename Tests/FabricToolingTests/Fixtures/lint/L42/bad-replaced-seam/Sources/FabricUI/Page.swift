/// A page the composition builds, with a seam its composition sets.
package final class Page {
    /// Shows the request popover; the composition sets it.
    package var showAsk: (Int) -> Void = { _ in }
    /// Chooses files from the system's panel.
    package var choose: (Int) -> Void = { _ in }
    /// Compares nothing.
    package var flag = false
}
