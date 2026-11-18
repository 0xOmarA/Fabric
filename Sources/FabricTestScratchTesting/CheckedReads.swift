package import Testing

// Reads of a collection the app produced (a view's rows, a menu's items, a window's subviews, a table's rows) that fail
// the test with a sentence when the collection is shorter than the test assumed, instead of trapping.
//
// A subscript past the end traps in Swift and `NSTableView` raises for a row past its last: either way the whole test
// process ends, every other test of the run goes with it, the issue a wait already recorded is never reported, and
// the system writes a crash report on the Mac (six on 2026-11-15). These record an issue that names what was read
// and how long it was, and throw, so the test ends there and the run goes on. FabricToolingTests'
// `TestReadGuardTests` finds reads in the test targets that bypass them.

/// The element at offset `index` of `elements`, or a recorded issue saying that `what` has fewer elements, thrown.
package func checked<Elements: Collection>(
    _ index: Int, of elements: Elements, _ what: @autoclosure () -> String, sourceLocation: SourceLocation = #_sourceLocation
) throws -> Elements.Element {
    try #require(
        index >= 0 ? elements.dropFirst(index).first : nil,
        "\(what()) has \(elements.count) \(elements.count == 1 ? "element" : "elements"), so it has none at \(index)",
        sourceLocation: sourceLocation)
}

/// `index`, once it is a row of a table that has `count` rows (`numberOfRows`); else a recorded issue saying so, thrown.
/// For `NSTableView.view(atColumn:row:makeIfNecessary:)` and `rowView(atRow:makeIfNecessary:)`, which raise for a
/// row past the last.
package func checkedRow(
    _ index: Int, of count: Int, _ what: @autoclosure () -> String, sourceLocation: SourceLocation = #_sourceLocation
) throws -> Int {
    try #require(
        (0..<count).contains(index), "\(what()) has \(count) \(count == 1 ? "row" : "rows"), so it has no row \(index)",
        sourceLocation: sourceLocation)
    return index
}
