package import AppKit
internal import FabricComponents
internal import FabricCore
package import FabricUI

/// F6 and ⇧F6 (DESIGN.md 3.0, 3.3.6, 3.29.8): keyboard focus moves to the next or previous region of the window, in the
/// order rail, list, conversation card, right card, composer, wrapping at the ends.
///
/// Each region takes focus on its first stop (3.32.5). With Keyboard Navigation on (the window's setting), that is the
/// region's first control in reading order: the rail's account tile, the list's Filter, the conversation header's star
/// (its next control where the star is not drawn), the right card's header capsule, the composer's field. With it off
/// those buttons take no focus, so the list takes it on its rows, the conversation card on its transcript and the right
/// card on the thread card's transcript or the first control of what it shows. A region that is not drawn (the right card
/// while closed, the list pane collapsed, the list and the conversation under a locked account's page, the composer of
/// an invite or a preview, everything under the sign-in page) is passed over. The list, the transcript, the right card
/// and the composer take focus through the window's focus owners, so Escape and the transient surfaces give it back where
/// it went: Escape in the right card closes it and returns focus to the owner before it. While an input method has
/// marked text in the focused view, the window gives F6 and ⇧F6 to that view instead, for the input method (C103).
extension MainWindowController {
    /// Moves focus one region in `direction`; handled whenever the window has a region to move to.
    package func cycleRegions(_ direction: FocusDirection) -> KeyEquivalentAnswer {
        let targets = regionTargets()
        guard let next = FocusRegion.next(after: focusedRegion, direction, among: Set(targets.keys)), let view = targets[next] else {
            return focusedRegion == nil ? .notHandled : .handled
        }
        giveFocus(view, as: next)
        return .handled
    }

    /// The right card's close button, and Escape with focus in the card (3.3.6): the card closes, and when F6 gave it
    /// focus, focus returns to the owner it came from. A thread shown there closes as the thread card's own close does
    /// (`closeThread()`: its draft saved, its header out of the slot, the card and the transcript letting go of the
    /// thread), whichever of the card's controls had focus. The profile panel shown there ends as its own close ends it
    /// (`closeDetails()`: the details closed, the account's presentation of the panel ended, its header out of the slot),
    /// so View says Show Details again and one ⌥⌘I, the header's title or its facepile opens the details anew; focus that
    /// was in the card and came from no owner goes to the conversation's transcript, as a thread's does.
    func closeRightCard() {
        if case .thread = inspector.content {
            closeThread()
            return
        }
        if details.panel != nil {
            let focusWasInCard = focusedRegion == .rightCard
            let fromSearch = search?.isOpen == true && search?.page.selectedPerson != nil
            let coveredResults = search?.presenter.item.isCollapsed == true
            closeDetails()
            if fromSearch, let search {
                focus.unregister(.rightCard)
                search.presenter.arrange(windowWidth: window?.frame.width ?? 0)
                if coveredResults || focusWasInCard || !(window?.firstResponder is NSView) {
                    window?.makeFirstResponder(search.page.document)
                }
                return
            }
            // A compact profile replaces Directories entirely. Resume on the same person, or the
            // search if they disappeared. Leave a still-visible field or sidebar focus alone.
            if let directoryPage, focusWasInCard || !(window?.firstResponder is NSView) {
                focus.unregister(.rightCard)
                window?.layoutIfNeeded()
                directoryPage.resumeAfterProfile()
                return
            }
            releaseRightCardFocus(otherwise: focusWasInCard && timeline.model != nil ? timeline.table : nil)
            return
        }
        split.showRightCard(false)
        releaseRightCardFocus(otherwise: nil)
    }

    /// The close of the details' own controls: the profile panel closes as the right card's close and Escape close it
    /// (`closeRightCard()`, focus given back as there), the details sheet as it always closes.
    func closeDetailsOrRightCard() {
        if details.panel != nil {
            closeRightCard()
        } else {
            closeDetails()
        }
    }

    /// The right card closed: when F6 gave it focus, focus returns to the owner before it, and the card's owner is
    /// forgotten either way, so no stale owner stays on the window's focus stack; otherwise `fallback`, when given, takes
    /// focus.
    func releaseRightCardFocus(otherwise fallback: NSView?) {
        if focus.current == .rightCard, focus.close(.rightCard) == .focused {
            return
        }
        focus.unregister(.rightCard)
        if let fallback {
            window?.makeFirstResponder(fallback)
        }
    }

    /// A detour can interrupt a draft or an edit of a sent message. Only the exact,
    /// still mounted field can take the next key, even when two editors share a room.
    func canResumeWriting(in field: ComposerTextView) -> Bool {
        guard lockedSlots.state == .active, let content = window?.contentView, field.isDescendant(of: content),
              !field.isHiddenOrHasHiddenAncestor, field.isEditable else { return false }
        return field === pane.composer?.textView || field === pane.inlineEditor?.composer.textView
            || field === threadCard.composer?.textView || field === threadCard.inlineEditor?.composer.textView
    }

    /// The region holding keyboard focus now, if any.
    package var focusedRegion: FocusRegion? {
        // A field editor is a subview of the field it edits, so the toolbar's search field reads as no region.
        guard let focused = window?.firstResponder as? NSView else {
            return nil
        }
        if focused === shell.sidebarDivider { return .sidebarDivider }
        if focused.isDescendant(of: pane.composerSurface) {
            return .composer
        }
        let regions: [(FocusRegion, NSView)] = [
            (.rightCard, shell.rightCard.view), (.conversation, shell.conversationCard.view), (.list, shell.listPane.view), (.rail, shell.rail),
        ]
        return regions.first { focused.isDescendant(of: $0.1) }?.0
    }

    /// The regions of the window's key-view loop after the toolbar, in DESIGN.md 3.32.5's order, each as the parts
    /// `KeyViewLoop` reads in turn: the rail (the account tile, the tabs, the spaces under them, then the + and the
    /// own avatar), then the split's items as they sit, the list pane with its footer lines, the conversation card with
    /// its composer's text view before the composer's buttons, the right card with its thread composer's the same way,
    /// and any card the split holds between them (search's results).
    func keyViewRegions() -> [[NSView]] {
        let rail = shell.rail
        var regions: [[NSView]] = [[rail.accountTile] + rail.tabTiles + [rail.spaceRegion, rail]]
        for item in split.splitViewItems {
            var parts: [NSView] = [item.viewController.view]
            if item === split.listItem {
                parts += item.bottomAlignedAccessoryViewControllers.map(\.view)
            } else if item === split.conversationItem {
                parts += Self.composerParts(text: pane.composer?.textView, box: pane.composerSurface)
            } else if item === split.rightCardItem {
                parts += Self.composerParts(text: threadCard.composer?.textView, box: threadCard.composerSurface)
            } else if let search, item === search.presenter.item, let picker = search.page.popover {
                parts.insert(picker, at: 0)
            }
            regions.append(parts)
        }
        return regions
    }

    /// The poll choices stay together in the key loop, including rows below their scroll viewport.
    private static func composerParts(text: NSView?, box: ComposerSurfaceView) -> [NSView] {
        var parts = text.map { [$0] } ?? []
        // The earlier draft sits immediately above the insertion point.
        // Shift-Tab can reach it without walking every formatting control.
        if box.noticeRow.content != .notice && !box.draftRetry.isHidden { parts.insert(box.noticeRow, at: 0) }
        if let poll = box.installedPoll, !poll.isHiddenOrHasHiddenAncestor {
            parts += [poll.choiceList, box.uploadStatus, box.trustRow, box.noticeRow, box.replyRow, poll]
        }
        return parts + [box]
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

    /// The control each region drawn now takes focus on: its first stop.
    package func regionTargets() -> [FocusRegion: NSView] {
        let stops = (window as? ShellWindow)?.keyboardNavigation() ?? NSApp.isFullKeyboardAccessEnabled
        var targets: [FocusRegion: NSView] = [:]
        targets[.rail] = drawn(shell.rail.accountTile)
        if let activityInbox, session?.listView.tab == .mentions {
            targets[.list] = drawn(activityInbox.keyboardTarget)
        } else if let unreadsList, session?.sidebar.replacement === unreadsList, let rows = drawn(unreadsList.keyboardTarget) {
            targets[.list] = rows
            targets[.sidebarDivider] = drawn(shell.sidebarDivider)
        } else if let session, let rows = drawn(session.list.table) {
            targets[.list] = stops ? drawn(session.list.header.filter).flatMap(Self.takingFocus) ?? rows : rows
            targets[.sidebarDivider] = drawn(shell.sidebarDivider)
        }
        if let page = pane.tabContent as? UnreadsListViewController {
            targets[.conversation] = drawn(page.keyboardTarget)
        } else if let start = pane.tabContent?.view as? CatchUpView {
            targets[.conversation] = (start.conversations + [start.browse]).compactMap(drawn).first
        } else if let browserTarget = directoryPage?.keyboardTarget ?? roomPreviewPage?.keyboardTarget ?? spaceBrowserPage?.keyboardTarget {
            targets[.conversation] = drawn(browserTarget)
        } else if timeline.model != nil, let transcript = drawn(timeline.table) {
            targets[.conversation] = stops ? Self.firstStop(in: header).flatMap(drawn) ?? transcript : transcript
        }
        if split.isRightCardShown {
            let headerStop = stops ? Self.firstStop(in: sideCard.slots.controller(in: .header)?.view ?? sideCard.header).flatMap(drawn) : nil
            if let headerStop {
                targets[.rightCard] = headerStop
            } else if case .thread = inspector.content {
                targets[.rightCard] = drawn(threadCard.awaitsRoot ? threadCard.header.close : threadCard.timeline.table)
            } else {
                targets[.rightCard] = Self.firstKeyView(in: shell.rightCard.view).flatMap(drawn)
            }
        }
        if case .composer = pane.standing {
            targets[.composer] = pane.composer.flatMap { drawn($0.textView) }
        }
        return targets
    }

    /// `view` when it takes keyboard focus now.
    private static func takingFocus(_ view: NSView) -> NSView? {
        view.canBecomeKeyView ? view : nil
    }

    /// The first control under `root` in reading order that takes keyboard focus now: the topmost row first, and in it
    /// the control nearest the leading edge.
    private static func firstStop(in root: NSView) -> NSView? {
        var stops: [NSView] = []
        func collect(_ view: NSView) {
            for subview in view.subviews where !subview.isHidden {
                if subview.canBecomeKeyView {
                    stops.append(subview)
                }
                collect(subview)
            }
        }
        collect(root)
        let leftToRight = root.userInterfaceLayoutDirection == .leftToRight
        return stops.min { first, second in
            let a = first.convert(first.bounds, to: nil)
            let b = second.convert(second.bounds, to: nil)
            if a.midY.rounded() != b.midY.rounded() {
                return a.midY > b.midY
            }
            return leftToRight ? a.minX < b.minX : a.maxX > b.maxX
        }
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
        let owner: FocusOwner?
        switch region {
        case .list:
            owner = .roomList
        case .conversation:
            owner = session?.shownRoom.map(FocusOwner.timeline)
        case .composer:
            owner = session?.shownRoom.map(FocusOwner.mainComposer)
        case .rightCard:
            // The card's first stop changes with what it shows, so it is registered as the card's owner each time.
            if let window {
                focus.register(view, as: .rightCard, in: window)
            }
            owner = .rightCard
        case .rail, .sidebarDivider:
            owner = nil
        }
        if let owner, focus.focus(owner) == .focused, window?.firstResponder === view {
            markArrival(in: region)
            return
        }
        window?.makeFirstResponder(view)
        markArrival(in: region)
    }

    /// The transcript shows it holds the keyboard F6 or Tab just gave it (N28F-5).
    private func markArrival(in region: FocusRegion) {
        if region == .conversation {
            timeline.showKeyboardArrival()
        }
    }
}
