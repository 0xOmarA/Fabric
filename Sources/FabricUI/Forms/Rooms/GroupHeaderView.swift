internal import AppKit
internal import FabricComponents

/// Connects the group's disclosure to the page's coordinated pointer and hover tracker.
final class GroupHeaderView: SpaceGroupDisclosure, RoomRowsHoverable {
    /// The group's identity in the page's tracker.
    let hoverElement: RoomRowsHover.Element
    /// The pointer over an actionable header.
    let pointerHand = PointerHand()

    /// Displays a group and connects its tracked pointer.
    init(row: NSView, title: String, collapsed: Bool) {
        hoverElement = .group(title)
        super.init(
            title: title, row: row, collapsed: collapsed, focusRing: KeyFocusRingView(radius: SpaceBrowserLayout.groupRadius),
            hoverInk: { FabricColor.resolved(.rowHover, in: DesignAppearance($0)).color },
            pressedInk: { ContentButtonLook.fill(of: .plain, in: .pressed, appearance: DesignAppearance($0)) })
        pointerHand.install(on: self) { [weak self] in self?.onClick != nil }
    }

    /// Records the changed hover with the rest of the directory rows.
    override func showHover(_ on: Bool) {
        if isHovered != on { HoverWork.lookChanges += 1 }
        super.showHover(on)
    }
}
