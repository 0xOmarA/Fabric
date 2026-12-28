package import AppKit

/// Holds a native Members row between mouse-down and an in-row release.
package final class MemberPressTable: NSTableView {
    /// Stable identity lets a reused index never open a different person.
    package var memberAt: (Int) -> AnyHashable? = { _ in nil }
    /// Applies the held appearance to the row at the given position.
    package var heldRowChanged: (Int?) -> Void = { _ in }
    /// Lets the roster update its hover while AppKit delivers drag events to the table.
    package var pointerDragged: (CGPoint) -> Void = { _ in }
    /// Invokes the existing member action only on release.
    package var openMember: (Int) -> Void = { _ in }
    /// Up above the first selectable row returns to the filter.
    package var moveToSearch: (Int) -> Bool = { _ in false }
    /// A hidden tab, the filter and the table can take turns owning the keyboard in one sheet.
    package var focusChanged: (Bool) -> Void = { _ in }
    /// The active press. A drag outside permanently cancels it.
    private var hold: (index: Int, member: AnyHashable)?
    /// Whether this sequence belongs to the table's member tracking.
    private var trackingPress = false

    override package func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        focusChanged(true)
        return true
    }

    override package func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        focusChanged(false)
        return true
    }

    override package func keyDown(with event: NSEvent) {
        if event.specialKey == .upArrow, event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
            moveToSearch(selectedRow) { return }
        super.keyDown(with: event)
    }

    /// Begins a press while leaving navigation and contextual commands to the host.
    private func beginMemberPress(at index: Int) -> Bool {
        guard let member = memberAt(index) else { return false }
        trackingPress = true
        hold = (index, member)
        heldRowChanged(index)
        return true
    }

    /// Drags out of the origin even if a later event re-enters it.
    private func dragMemberPress(to index: Int) {
        guard let hold, (hold.index != index || memberAt(index) != hold.member) else { return }
        self.hold = nil
        heldRowChanged(nil)
    }

    /// Cancels a press when new data reused or moved its original native row.
    package func checkHeldMember() {
        if let hold { dragMemberPress(to: hold.index) }
    }

    /// Clears the pressed face and opens only the member which still owns the origin.
    private func releaseMemberPress(at index: Int, in window: NSWindow?) {
        let held = hold
        hold = nil
        trackingPress = false
        heldRowChanged(nil)
        if let held, held.index == index, memberAt(index) == held.member {
            window?.makeFirstResponder(self)
            selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            openMember(index)
        }
    }

    /// The context menu and non-member rows retain ordinary AppKit tracking.
    override package func mouseDown(with event: NSEvent) {
        let index = pressIndex(at: event)
        guard !event.modifierFlags.contains(.control), beginMemberPress(at: index) else {
            super.mouseDown(with: event)
            return
        }
    }

    /// Tracks a held member without activating the native row target on the way out.
    override package func mouseDragged(with event: NSEvent) {
        if trackingPress {
            dragMemberPress(to: pressIndex(at: event))
            pointerDragged(event.locationInWindow)
        } else {
            super.mouseDragged(with: event)
        }
    }

    /// The same press rule applies on a mouse-up delivered after a drag out of the field.
    override package func mouseUp(with event: NSEvent) {
        if trackingPress {
            releaseMemberPress(at: pressIndex(at: event), in: event.window)
        } else {
            super.mouseUp(with: event)
        }
    }

    /// Returns no row when the pointer leaves the visible table, including its horizontal bounds.
    private func pressIndex(at event: NSEvent) -> Int {
        let point = convert(event.locationInWindow, from: nil)
        return visibleRect.contains(point) ? row(at: point) : -1
    }
}
