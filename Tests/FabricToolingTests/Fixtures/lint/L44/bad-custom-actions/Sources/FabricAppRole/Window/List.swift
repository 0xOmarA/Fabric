import AppKit

/// A list whose table gets an action set on it.
final class ListController {
    /// The table.
    let table = NSTableView()

    /// Gives the table its action, set.
    func build() {
        table.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Update") { true }])
    }
}
