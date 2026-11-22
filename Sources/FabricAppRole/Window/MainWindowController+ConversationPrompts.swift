internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricRuntime
internal import FabricUI
internal import os

/// A question or form the window shows about one conversation (a message's deletion, a position to send, a person's
/// removal, a report): it belongs to that conversation of its account.
@MainActor
struct ConversationPrompt {
    /// The conversation it is about.
    let room: RoomId
    /// Its account.
    let account: AccountKey
    /// Whether the open details of the conversation keep it too (a person's removal asked from a space's details).
    let details: Bool
    /// Whether it still shows.
    let isShown: @MainActor () -> Bool
    /// Takes it down; nothing it asked is done.
    let close: @MainActor () -> Void
}

/// Questions about a conversation follow the conversation: one that shows when the window moves to
/// another conversation or account (a notification's click, a link, the keyboard) closes and does nothing, and an answer
/// acts only while its conversation still shows, so a sheet never sits over a conversation it does not act on. A
/// question asked from a conversation's details (a person's removal, a request declined) also stays while those details
/// show, as a space's details do over another conversation, and closes with them.
///
/// ```swift
/// ask(about: room, of: account) { session.ui.confirmDelete(preview, on: window, answer: $0) } answer: { answer in ... }
/// ```
extension MainWindowController {
    /// Whether the window shows `room` of `account` now.
    func shows(_ room: RoomId, of account: AccountKey) -> Bool {
        session?.surface.key == account && session?.shownRoom == room
    }

    /// Whether the window shows `room` of `account` as its conversation or, when `details`, in its open details.
    private func keeps(_ room: RoomId, of account: AccountKey, details withDetails: Bool) -> Bool {
        shows(room, of: account) || (withDetails && session?.surface.key == account && details.account == account && details.room == room)
    }

    /// Asks, through `ask`, a question about `room` of `account`: it closes when the window stops showing that
    /// conversation (or, with `details`, those details too), and `answer` hears only an answer given while it shows.
    func ask<Answer>(
        about room: RoomId, of account: AccountKey, details withDetails: Bool = false,
        _ ask: (_ answer: @escaping @MainActor (Answer) -> Void) -> ShownPrompt?, answer: @escaping @MainActor (Answer) -> Void
    ) {
        let shown = ask { [weak self] value in
            guard let self, self.keeps(room, of: account, details: withDetails) else {
                Log.ui.notice("an answer about a conversation the window no longer shows was not acted on")
                return
            }
            answer(value)
        }
        guard let shown, shown.isShown else {
            return
        }
        keep(room, of: account, details: withDetails, isShown: { [weak shown] in shown?.isShown == true }, close: { [weak shown] in shown?.dismiss() })
    }

    /// Shows a call notice only in its initiating conversation and dismisses it when the user leaves.
    func informCallResult(_ message: String, about room: RoomId, in session: AccountSession) {
        guard session.ui.isLive else { return }
        let account = session.surface.key
        guard shows(room, of: account), shownFacts?.room == room, lockedSlots.state == .active else {
            session.pendingCallMessages[room] = message
            return
        }
        guard let shown = session.ui.inform(message, on: window), shown.isShown else { return }
        keep(room, of: account, details: false, isShown: { [weak shown] in shown?.isShown == true }, close: { [weak shown] in shown?.dismiss() })
    }

    /// Keeps the form shown now as one about `room` of `account` (or, with `details`, its details too): it closes when
    /// the window stops showing them, as a question does.
    func keepForm(about room: RoomId, of account: AccountKey, details withDetails: Bool) {
        guard let sheet = form?.window else {
            return
        }
        keep(
            room, of: account, details: withDetails, isShown: { [weak self, weak sheet] in sheet != nil && self?.form?.window === sheet },
            close: { [weak self, weak sheet] in
                if let sheet, self?.form?.window === sheet {
                    self?.closeForm()
                }
            })
    }

    /// Keeps what `isShown` and `close` stand for as belonging to `room` of `account`.
    private func keep(
        _ room: RoomId, of account: AccountKey, details withDetails: Bool, isShown: @escaping @MainActor () -> Bool, close: @escaping @MainActor () -> Void
    ) {
        conversationPrompts.removeAll { !$0.isShown() }
        conversationPrompts.append(ConversationPrompt(room: room, account: account, details: withDetails, isShown: isShown, close: close))
    }

    /// The name of `room` as the window knows it now: the shown conversation's, else its row's in the list (a space's
    /// tile in the rail included); nil when the window holds no name for it.
    func knownName(of room: RoomId, in session: AccountSession) -> String? {
        if let facts = shownFacts, facts.room == room {
            return conversationName(of: room, facts: facts, in: session)
        }
        if let item = session.list.displayed.first(where: { $0.id == room }) {
            return RoomListText.title(item.title, locale: parts.locale)
        }
        return nil
    }

    /// Closes every question about a conversation the window no longer shows; none of them does anything.
    func closePromptsOfAnotherConversation() {
        conversationPrompts.removeAll { !$0.isShown() }
        let leaving = conversationPrompts.filter { !keeps($0.room, of: $0.account, details: $0.details) }
        guard !leaving.isEmpty else {
            return
        }
        conversationPrompts.removeAll { !keeps($0.room, of: $0.account, details: $0.details) }
        Log.ui.notice("questions about a conversation the window left were closed: \(leaving.count, privacy: .public)")
        for entry in leaving {
            entry.close()
        }
    }
}
