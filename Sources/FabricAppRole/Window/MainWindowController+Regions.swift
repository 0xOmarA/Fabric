internal import AppKit
internal import FabricCore
package import FabricUI

/// F6 and ⇧F6 (DESIGN.md 3.0, 3.3.6, 3.29.8): keyboard focus moves to the next or previous region of the window, in the
/// order rail, list, conversation card, right card, composer, wrapping at the ends.
///
/// Each region takes focus on one control: the rail on its account tile, the list on its rows, the conversation card
/// on its transcript, the right card on the thread card's transcript or the first control of what it shows, the composer
/// on its field. A region that is not drawn (the right card while closed, the list pane collapsed, the list and the
/// conversation under a locked account's page, the composer of an invite or a preview, everything under the sign-in
/// page) is passed over. The list, the transcript and the composer take focus through the window's focus owners, so
/// Escape and the transient surfaces give it back where it went. While an input method has marked text in the focused
/// view, the window gives F6 and ⇧F6 to that view instead, for the input method (C103).
extension MainWindowController {
    /// Moves focus one region in `direction`; handled whenever the window has a region to move to.
    func cycleRegions(_ direction: FocusDirection) -> KeyEquivalentAnswer {
        let targets = regionTargets()
        guard let next = FocusRegion.next(after: focusedRegion, direction, among: Set(targets.keys)), let view = targets[next] else {
            return focusedRegion == nil ? .notHandled : .handled
        }
        giveFocus(view, as: next)
        return .handled
    }

    /// The region holding keyboard focus now, if any.
    package var focusedRegion: FocusRegion? {
        // A field editor is a subview of the field it edits, so the toolbar's search field reads as no region.
        guard let focused = window?.firstResponder as? NSView else {
            return nil
        }
        if focused.isDescendant(of: pane.composerSurface) {
            return .composer
        }
        let regions: [(FocusRegion, NSView)] = [
            (.rightCard, shell.rightCard.view), (.conversation, shell.conversationCard.view), (.list, shell.listPane.view), (.rail, shell.rail),
            (.rail, shell.rail.spaceColumn),
        ]
        return regions.first { focused.isDescendant(of: $0.1) }?.0
    }

    /// The regions of the window's key-view loop after the toolbar, in DESIGN.md 3.32.5's order, each as the parts
    /// `KeyViewLoop` reads in turn: the rail (the account tile, the tabs, the space column, then the + and the own
    /// avatar), then the split's items as they sit, the list pane with its footer lines, the conversation card with
    /// its composer's text view before the composer's buttons, the right card with its thread composer's the same way,
    /// and any card the split holds between them (search's results).
    func keyViewRegions() -> [[NSView]] {
        let rail = shell.rail
        var regions: [[NSView]] = [[rail.accountTile] + rail.tabTiles + [rail.spaceColumn, rail]]
        for item in split.splitViewItems {
            var parts: [NSView] = [item.viewController.view]
            if item === split.listItem {
                parts += item.bottomAlignedAccessoryViewControllers.map(\.view)
            } else if item === split.conversationItem {
                parts += Self.composerParts(text: pane.composer?.textView, box: pane.composerSurface)
            } else if item === split.rightCardItem {
                parts += Self.composerParts(text: threadCard.composer?.textView, box: threadCard.composerSurface)
            }
            regions.append(parts)
        }
        return regions
    }

    /// A composer's parts of the key-view loop: its text view, then its box with the box's buttons.
    private static func composerParts(text: NSView?, box: NSView) -> [NSView] {
        (text.map { [$0] } ?? []) + [box]
    }

    /// The window's typing announcer: on the window's clock, poster and screen reader, speaking while keyboard focus is
    /// in the shown conversation.
    func makeTypingAnnouncer() -> TypingAnnouncer {
        TypingAnnouncer(clock: parts.clock, screenReader: parts.screenReader, poster: parts.poster) { [weak self] in
            self?.conversationHasFocus ?? false
        }
    }

    /// Whether keyboard focus is in the shown conversation: its transcript or its composer.
    var conversationHasFocus: Bool {
        focusedRegion == .conversation || focusedRegion == .composer
    }

    /// The control each region drawn now takes focus on.
    func regionTargets() -> [FocusRegion: NSView] {
        var targets: [FocusRegion: NSView] = [:]
        targets[.rail] = drawn(shell.rail.accountTile)
        targets[.list] = session.flatMap { drawn($0.list.table) }
        targets[.conversation] = timeline.model == nil ? nil : drawn(timeline.table)
        if split.isRightCardShown {
            if case .thread = inspector.content {
                targets[.rightCard] = drawn(threadCard.timeline.table)
            } else {
                targets[.rightCard] = Self.firstKeyView(in: shell.rightCard.view).flatMap(drawn)
            }
        }
        targets[.composer] = pane.composer.flatMap { drawn($0.textView) }
        return targets
    }

    /// `view` when it is drawn in this window: in it, and neither it nor an ancestor hidden.
    private func drawn(_ view: NSView) -> NSView? {
        guard let content = window?.contentView, view.isDescendant(of: content), !view.isHiddenOrHasHiddenAncestor else {
            return nil
        }
        return view
    }

    /// The first view under `root`, depth first in subview order, that can take keyboard focus from the key-view loop.
    private static func firstKeyView(in root: NSView) -> NSView? {
        for subview in root.subviews where !subview.isHidden {
            if subview.canBecomeKeyView {
                return subview
            }
            if let found = firstKeyView(in: subview) {
                return found
            }
        }
        return nil
    }

    /// Gives `view` focus as `region`'s control: through the focus owner the region has, so Escape and transient
    /// surfaces return to it, and directly otherwise.
    private func giveFocus(_ view: NSView, as region: FocusRegion) {
        let owner: FocusOwner? =
            switch region {
            case .list: .roomList
            case .conversation: session?.shownRoom.map(FocusOwner.timeline)
            case .composer: session?.shownRoom.map(FocusOwner.mainComposer)
            case .rail, .rightCard: nil
            }
        if let owner, focus.focus(owner) == .focused, window?.firstResponder === view {
            return
        }
        window?.makeFirstResponder(view)
    }
}
