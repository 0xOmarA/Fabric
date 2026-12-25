internal import AppKit
internal import FabricComponents
package import FabricCore
internal import FabricPresentation
internal import FabricRichText
internal import FabricSync
internal import FabricTextLayout

/// Resolves shortcuts against the same message and permission context as the row menu.
extension TimelineViewController {
    /// Installs one handler per command for a window that can show several timelines.
    package static func registerMessageShortcuts(
        in dispatcher: ShortcutDispatcher, focusedTimeline: @escaping () -> TimelineViewController?
    ) {
        for (action, command) in MessageShortcuts.rowCommands {
            dispatcher.register(
                command, isInScope: { focusedTimeline()?.shortcutItem != nil },
                isEnabled: { focusedTimeline()?.availableShortcutAction(action) != nil },
                perform: { focusedTimeline()?.performShortcutAction(action) })
        }
        for action in MessageListCommand.allCases {
            dispatcher.register(
                action.shortcut, isInScope: { focusedTimeline()?.shortcutItem != nil },
                isEnabled: { focusedTimeline()?.listShortcutOperation(action) != nil },
                perform: { focusedTimeline()?.listShortcutOperation(action)?() })
        }
    }

    /// Focuses a message shown here, or selects it when an opening around that event finishes.
    package func focusUnreadMessage(_ event: EventId) {
        FormKit.window(of: table)?.makeFirstResponder(table)
        keyboardLanding = .event(event)
        applyKeyboardLanding()
    }

    /// Only the focused table can pick up an outstanding key press.
    func applyKeyboardLanding() {
        guard let landing = keyboardLanding else { return }
        guard table.keyboardFocus == .focused else {
            keyboardLanding = nil
            return
        }
        let target: Int?
        switch landing {
        case .event(let event): target = TimelineItem.index(ofRow: .item(.event(event)), in: displayed)
        case .latest:
            guard shownHoldsNewest else { return }
            target = movementTarget(.newest)
        }
        guard let target else { return }
        keyboardLanding = nil
        selectForKeyboard(target)
    }

    /// The linked own event of a recent composer send, while its message menu still offers deletion.
    package func deletableSentMessage(_ transaction: TransactionId) -> EventId? {
        guard let item = displayed.first(where: { $0.id == .item(.outgoing(transaction)) }),
            case .message(let message) = item.content, message.header.authorship == .own,
            TimelineRowAction.available(for: item, in: rowContext).contains(.delete)
        else {
            return nil
        }
        return item.shownEvent
    }

    /// The selected message or actionable row. The window supplies this timeline only while its table has focus.
    private var shortcutItem: TimelineItem? {
        guard model != nil, !view.isHiddenOrHasHiddenAncestor,
            let row = table.selectedRowIndexes.first, displayed.indices.contains(row)
        else {
            return nil
        }
        return displayed[row]
    }

    /// Resolves the command to the action this row currently offers. Pin and Unpin share a command.
    private func availableShortcutAction(_ action: TimelineRowAction) -> TimelineRowAction? {
        guard let item = shortcutItem else {
            return nil
        }
        if case .undecryptable(_, let reason) = item.content,
            UndecryptableText.fixes(of: reason, remedies: rowContext.remedies).contains(where: { $0.action == action })
        {
            return action
        }
        let offered = TimelineRowAction.available(for: item, in: rowContext)
        if action == .replyInThread, let model, case .thread = model.key.thread {
            return offered.contains(.reply) ? .reply : nil
        }
        if action == .pin {
            return offered.first { $0 == .pin || $0 == .unpin }
        }
        if action == .delete, TimelineRowHeader.header(of: item.content)?.authorship != .own {
            return nil
        }
        return offered.contains(action) ? action : nil
    }

    /// Runs the selected row's action through the same receiver as its context menu.
    private func performShortcutAction(_ command: TimelineRowAction) {
        guard let item = shortcutItem, let action = availableShortcutAction(command) else {
            return
        }
        if action == .explainUnreadable, let row = table.rowView(atRow: table.selectedRow, makeIfNecessary: false) as? TimelineRowView {
            row.perform(action)
        } else {
            perform(action, on: item)
        }
    }
}

/// Keyboard movement and the list controls, using existing selection and scrolling operations.
extension TimelineViewController {
    /// An entry key can first select a row before focused-message commands become active.
    func enterByNavigationKey(_ event: NSEvent) -> Bool {
        guard let action = MessageListCommand.entryCommands.first(where: { candidate in
            let command = candidate.shortcut
            return command.defaultKeys.contains { $0.matches(event) }
                && ShortcutBindings.shared.keys(for: command).contains { $0.matches(event) }
        }) else {
            return false
        }
        listShortcutOperation(action)?()
        return true
    }

    /// The available operation for a registered list command.
    private func listShortcutOperation(_ action: MessageListCommand) -> (() -> Void)? {
        switch action {
        case .newest where !shownHoldsNewest:
            return {
                self.keyboardLanding = .latest
                self.jumpToLatestRows(nil)
            }
        case .previous, .next, .pageUp, .pageDown, .oldest, .newest, .previousDay, .nextDay:
            guard let target = movementTarget(action) else { return nil }
            return { self.selectForKeyboard(target) }
        case .scroll:
            return { self.scrollOneScreen() }
        case .more:
            guard let row = focusedRowView else { return nil }
            return { _ = self.openMessageMenu(of: row, from: row, placement: .besideLeading) }
        case .firstReaction, .secondReaction, .thirdReaction:
            guard let item = shortcutItem, let key = quickReaction(action, on: item) else { return nil }
            return { self.interact(.toggleReaction(key), on: item, anchor: nil) }
        case .original:
            guard let row = focusedRowView, row.openableQuote != nil else { return nil }
            return { row.showOriginal() }
        case .revealSpoiler:
            guard let row = focusedRowView, row.textView.hasCoveredSpoiler else { return nil }
            return { row.revealSpoilers() }
        case .play:
            guard let media = focusedRowView?.visibleMediaBox, media.offersPlay else { return nil }
            return { _ = media.togglePlayback() }
        case .jumpLatest:
            return { self.jumpToLatestRows(nil) }
        case .jumpUnread:
            guard !unreadBar.isHidden || jumpPills[.unreadAbove]?.isHidden == false else { return nil }
            return { self.jumpToNewLine(nil) }
        case .jumpMention:
            guard jumpPills[.mentionsAbove]?.isHidden == false else { return nil }
            return { self.jumpToMention(nil) }
        case .retryJump:
            guard let status = loadedJumpStatus, !status.isHidden, !status.retry.isHidden else { return nil }
            return { self.retryJump(nil) }
        case .olderWindow, .newerWindow:
            guard let item = displayed.first(where: {
                $0.content == .windowEdge(action == .olderWindow ? .older : .newer)
            }) else { return nil }
            return { self.perform(.loadMissing, on: item) }
        case .profile:
            guard let item = shortcutItem, let user = TimelineRowHeader.header(of: item.content)?.sender else { return nil }
            return { self.open(.mention(.user(user))) }
        case .openLink, .copyAddress:
            guard let row = focusedRowView, let link = onlyLink(in: row) else { return nil }
            if action == .openLink {
                return { _ = link.accessibilityPerformPress() }
            }
            guard case .link(let target) = link.target else { return nil }
            return { row.copyAddress(target.url.rawValue) }
        case .openPreview, .hidePreview, .previewPicture:
            guard let previews = focusedRowView?.previewCards, previews.count == 1, let card = previews.first else { return nil }
            switch action {
            case .openPreview: return card.onOpen
            case .hidePreview: return card.onHide
            default: return card.onOpenPicture
            }
        case .retryMedia:
            guard let item = shortcutItem, let media = focusedRowView?.visibleMediaBox, !media.action.isHidden else { return nil }
            return { self.retryMedia(of: item) }
        case .focusPoll:
            guard let row = focusedRowView, !row.pollOptionButtons.isEmpty else { return nil }
            return { _ = row.enterPollControls(last: false) }
        case .seenBy:
            guard let item = shortcutItem, let event = MessageMenuReceipts.seenEvent(of: item) else { return nil }
            return { self.showSeenBy(event, excluding: TimelineRowHeader.header(of: item.content)?.sender) }
        }
    }

    /// A message shortcut can open a link directly when its destination is unambiguous.
    private func onlyLink(in row: TimelineRowView) -> TextRegionElement? {
        let links = row.textView.regionElements(parent: row).compactMap { element -> TextRegionElement? in
            guard let region = element as? TextRegionElement else { return nil }
            switch region.target {
            case .link, .mention: return region
            case .spoiler, .disclosure: return nil
            }
        }
        guard let first = links.first, links.allSatisfy({ $0.target == first.target }) else { return nil }
        return first
    }

    /// The existing row view used for commands that need a drawn control or an anchor.
    private var focusedRowView: TimelineRowView? {
        guard shortcutItem != nil else { return nil }
        return table.rowView(atRow: table.selectedRow, makeIfNecessary: false) as? TimelineRowView
    }

    /// The requested position in the hover bar's enabled list of emoji.
    private func quickReaction(_ action: MessageListCommand, on item: TimelineItem) -> String? {
        let bar = HoverBarCells.cells(for: item, context: rowContext, recents: environment.reactions.list)
        let emoji = bar.cells.filter { cell in
            if case .emoji(_) = cell { true } else { false }
        }
        let position = switch action {
        case .firstReaction: 0
        case .secondReaction: 1
        case .thirdReaction: 2
        default: -1
        }
        guard emoji.indices.contains(position), case .emoji(let key) = emoji[position], !bar.disabled.contains(.emoji(key)) else {
            return nil
        }
        return key
    }

    /// Selects an actual message, skipping date and unread separators. Initial movement starts within the visible page.
    private func movementTarget(_ action: MessageListCommand) -> Int? {
        let messages = displayed.indices.filter { index in
            let item = displayed[index]
            if case .outgoing = item.content { return true }
            return TimelineRowHeader.header(of: item.content) != nil
        }
        guard let oldest = messages.first, let newest = messages.last else { return nil }
        let viewport = scrollView.contentView.documentVisibleRect
        let visible = table.rows(in: viewport)
        let shown = messages.filter { NSLocationInRange($0, visible) }
        let selected = table.selectedRowIndexes.first
        switch action {
        case .previous: return selected.flatMap { row in messages.last { $0 < row } } ?? (selected == nil ? shown.last : nil)
        case .next: return selected.flatMap { row in messages.first { $0 > row } } ?? (selected == nil ? shown.first : nil)
        case .oldest: return oldest
        case .newest: return newest
        case .pageUp:
            let top = selected.map { table.rect(ofRow: $0).minY } ?? viewport.minY
            return messages.last { table.rect(ofRow: $0).minY <= top - viewport.height } ?? oldest
        case .pageDown:
            let top = selected.map { table.rect(ofRow: $0).minY } ?? viewport.minY
            return messages.first { table.rect(ofRow: $0).minY >= top + viewport.height } ?? newest
        case .previousDay, .nextDay:
            return dayTarget(action, near: selected ?? shown.first ?? oldest, messages: messages)
        default:
            return nil
        }
    }

    /// Finds the message under the adjacent date separator.
    private func dayTarget(_ action: MessageListCommand, near row: Int, messages: [Int]) -> Int? {
        let dividers = displayed.indices.filter {
            if case .daySeparator = displayed[$0].content { true } else { false }
        }
        let divider: Int?
        if action == .previousDay {
            divider = dividers.last(where: { $0 <= row }).flatMap { current in
                dividers.last { $0 < current }
            }
        } else {
            divider = dividers.first { $0 > row }
        }
        guard let divider else { return nil }
        return messages.first { $0 > divider }
    }

    /// Moves focus, scrolling only if the next message would be out of view.
    private func selectForKeyboard(_ index: Int) {
        let viewport = scrollView.contentView.documentVisibleRect
        let row = table.rect(ofRow: index)
        if !viewport.intersects(row) {
            model?.keepOpeningPosition()
            table.scrollRowToVisible(index)
        }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    }

    /// Space reads the next screen after the existing media and spoiler controls have first refusal.
    private func scrollOneScreen() {
        guard !selectionKey(.space) else { return }
        let clip = scrollView.contentView
        let viewport = clip.documentVisibleRect
        let next = min(viewport.minY + viewport.height, max(table.rowsHeight - viewport.height, viewport.minY))
        guard next > viewport.minY else { return }
        model?.keepOpeningPosition()
        table.deselectAll(nil)
        clip.scroll(to: NSPoint(x: viewport.minX, y: next))
        scrollView.reflectScrolledClipView(clip)
    }
}
