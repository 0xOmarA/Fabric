internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricStore
internal import FabricStrings
internal import FabricUI

/// Adds message actions to the main window's shortcut dispatcher.
extension MainWindowController {
    /// Registers commands against the current conversation and current first responder.
    func registerMessageShortcuts(in window: ShellWindow) {
        let dispatcher = window.shortcuts
        TimelineViewController.registerMessageShortcuts(in: dispatcher) { [weak self] in
            self?.focusedMessageTimeline
        }
        dispatcher.register(
            MessageShortcuts.editLast,
            isInScope: { [weak self] in self?.focusedMessageComposer != nil },
            isEnabled: { [weak self] in self?.lastOwnMessageToEdit() != nil && self?.focusedMessageComposer?.canEditLastSentMessage == true },
            perform: { [weak self] in self?.focusedMessageComposer?.editLastSentMessage() })
        dispatcher.register(
            MessageShortcuts.closeThread,
            isInScope: { [weak self] in self?.threadTranscriptHasFocus == true },
            perform: { [weak self] in self?.closeThread() })
        dispatcher.register(
            MessageShortcuts.markRead,
            isInScope: { [weak self] in self?.focusedMessageTimeline != nil },
            isEnabled: { [weak self] in self?.focusedMessageTimeline != nil },
            perform: { [weak self] in self?.escapeFromMessages() })
        dispatcher.register(
            MessageShortcuts.markAllRead,
            isEnabled: { [weak self] in self?.mayMarkConversationsRead == true },
            perform: { [weak self] in self?.confirmMarkAllConversationsRead() })
        dispatcher.register(
            MessageShortcuts.markUnread,
            isEnabled: { [weak self] in self?.canPerformMenuItem(.markAsRead) == true },
            perform: { [weak self] in self?.markShownConversationUnread() })
    }

    /// An eligible just-sent own message takes the current Undo key before the text system's Undo item.
    func answerUndoSend(_ event: NSEvent) -> KeyEquivalentAnswer {
        guard ShortcutBindings.shared.keys(for: WindowShortcuts.undo).contains(where: { $0.matches(event) }),
            lockedSlots.state == .active, (window as? ShellWindow)?.isUnderSheet == false, let field = focusedMessageComposer
        else {
            return .notHandled
        }
        let target = messageTimeline
        let composer = target === threadCard.timeline ? threadCard.composer : pane.composer
        guard let composer, composer.textView === field, let transaction = composer.undoableTextSend, let key = target.shownTimeline,
            let sent = target.deletableSentMessage(transaction)
        else {
            return .notHandled
        }
        deleteEvent(sent, in: key) { [weak composer] in
            composer?.restoreUnsentText(transaction)
        }
        return .handled
    }

    /// The main or thread composer when it owns the keyboard.
    private var focusedMessageComposer: ComposerTextView? {
        let composer = messageTimeline === threadCard.timeline ? threadCard.composer : pane.composer
        guard lockedSlots.state == .active, let field = composer?.textView, window?.firstResponder === field,
            !field.isHiddenOrHasHiddenAncestor
        else {
            return nil
        }
        return field
    }

    /// Whether the keyboard is in the currently shown thread transcript.
    private var threadTranscriptHasFocus: Bool {
        focusedMessageTimeline === threadCard.timeline
    }

    /// The displayed transcript with keyboard focus, including the thread's own transcript.
    private var focusedMessageTimeline: TimelineViewController? {
        let target = messageTimeline
        guard lockedSlots.state == .active, window?.firstResponder === target.table,
            !target.view.isHiddenOrHasHiddenAncestor, target.model != nil
        else {
            return nil
        }
        return target
    }

    /// Escape closes the focused thread, or clears the main transcript's selection and marks the room read.
    private func escapeFromMessages() {
        guard let target = focusedMessageTimeline else {
            return
        }
        if target === threadCard.timeline {
            closeThread()
            return
        }
        target.table.deselectAll(nil)
        if mayMarkConversationsRead {
            target.markConversationRead(nil)
        }
    }

    /// Read operations stay gated by the selected account's capabilities.
    private var mayMarkConversationsRead: Bool {
        lockedSlots.state == .active && session?.capabilities.current.availability(of: .markRead) == .offered
    }

    /// The separate Mark as Unread command always sets the unread flag.
    private func markShownConversationUnread() {
        guard let session, let room = session.shownRoom, session.capabilities.current.availability(of: .markUnread) == .offered else {
            return
        }
        setRead(room, to: false, in: session)
    }

    /// The account-wide action reads every unread joined conversation, then asks before marking the set read.
    private func confirmMarkAllConversationsRead() {
        guard mayMarkConversationsRead, let session else {
            return
        }
        let readers = session.surface.readers
        session.ui.spawn { [weak self, weak session] ui in
            guard let rooms = try? await readers.read({ snapshot throws(StoreFailure) in
                try RoomListDefinition.unreadJoinedRooms(in: snapshot)
            }).value, !rooms.isEmpty, let self, let session, session.drawsInWindow, self.mayMarkConversationsRead else {
                return
            }
            let question = Confirmation(
                message: L10n.shortcutMessageMarkAllReadQuestion(), detail: L10n.shortcutMessageMarkAllReadDetail(),
                confirmTitle: L10n.sidebarMarkAllAsRead(), defaultButton: .cancel)
            ui.confirm(question, on: self.window) { [weak self, weak session] answer in
                guard case .confirmed = answer, let self, let session, session.drawsInWindow, self.mayMarkConversationsRead else {
                    return
                }
                for room in rooms {
                    self.setRead(room, to: true, in: session)
                }
            }
        }
    }
}
