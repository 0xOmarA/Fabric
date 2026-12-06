internal import AppKit
internal import FabricAccount
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import FabricWork
internal import os

/// The message menu's Forward… and Pin to Conversation or Unpin from Conversation (DESIGN.md 3.8.5): Forward… asks which
/// conversation and sends a copy there through its send queue (`MessageForwarding`), then confirms it with the "Forwarded
/// to …" toast (C70), or says in the notice row of the card's composer why no copy went; Pin and Unpin apply at once with
/// no question (3.30.9), through the account's pinned-list edit (`AccountPins`, DC 13.2 and 13.3), which reads the
/// server's list first and keeps every entry it does not touch.
extension MainWindowController {
    /// The confirmed destination and original source kept together through a possible explicit retry.
    private struct ForwardAttempt {
        /// The failed entry's identity through repeated attempts.
        let id = UUID()
        /// The original message.
        let event: EventId
        /// The source timeline, which may have since closed.
        let source: TimelineKey
        /// The exact room the user chose.
        let destination: RoomId
        /// The destination as it appeared in its chooser, with a distinguishing address when needed.
        let name: String
        /// The comment written to go before the copy; none when empty.
        var comment: FirstMessage?
    }

    /// Forward… on `event` of `timeline`: the chooser offers the conversations the account may send the copy to, and a
    /// copy recorded in the chosen one's send queue shows the "Forwarded to …" toast over the conversation card.
    ///
    /// A forward that sends no copy is reported in the source composer's notice row or in the originating account's
    /// sidebar if that card has closed (DESIGN 3.0, C-119). A copy the send queue later refuses shows as Not Delivered
    /// in its destination [S12]. The rows offer Forward… only while a conversation qualifies (`ForwardReachModel`).
    func forwardEvent(_ event: EventId, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let surface = session.surface
        let forwarding = MessageForwarding(user: surface.account.userId, readers: surface.readers, sends: surface.sends)
        let locale = parts.locale
        session.ui.spawn { [weak self, weak session] ui in
            guard let self, let session else { return }
            let destinations: [ConversationChoice]
            do throws(CommandSubmitFailure) {
                destinations = try await forwarding.destinations(locale: locale)
            } catch {
                self.sayForwardFailure(.forwardFailed(error), from: timeline, in: session)
                return
            }
            guard !destinations.isEmpty else {
                self.sayForwardFailure(.forwardNoDestination, from: timeline, in: session)
                return
            }
            guard self.session === session else { return }
            let items = Dictionary(session.listModel.content.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let presence = Self.ownPresence(of: session)
            let listed = destinations.map { destination in
                var choice = destination
                if let item = items[destination.room] {
                    if item.ownConversation {
                        // The room has no name of its own: the list names it after the account, as the sidebar does.
                        choice = ConversationChoice(room: destination.room, name: RoomListText.title(item.title, locale: locale))
                        choice.own = true
                        choice.presence = presence
                    }
                    choice.face = Self.forwardFace(of: item)
                }
                return choice
            }
            // Slack lists the account's conversation with itself first, as "Name (you)".
            let choices = listed.filter(\.own) + listed.filter { !$0.own }
            let message = self.forwardSubject(of: event, in: timeline, listed: items[timeline.room], session: session)
            ui.chooseConversation(from: choices, about: message, on: self.window) { [weak self, weak session] choice in
                let picked: (room: RoomId, comment: FirstMessage?)? =
                    switch choice {
                    case .chosen(let room): (room, nil)
                    case .chosenWithComment(let room, let comment): (room, comment)
                    case .cancelled: nil
                    }
                guard let self, let session, let picked, let index = choices.firstIndex(where: { $0.room == picked.room }) else {
                    return
                }
                let name = ConversationChoice.display(choices)[index].menuTitle
                var attempt = ForwardAttempt(event: event, source: timeline, destination: picked.room, name: name)
                attempt.comment = picked.comment
                self.submitForward(attempt, in: session, through: forwarding)
            }
        }
    }

    /// What Forward…'s modal shows of `event` of `timeline`: its sender, time and body as the transcript draws it, where
    /// it was sent ("Direct Message" for a person's conversation), whether Slack calls it private, and Copy Link.
    private func forwardSubject(of event: EventId, in timeline: TimelineKey, listed: RoomListItem?, session: AccountSession) -> ForwardSubject {
        let person = listed?.face.person != nil
        let room = listed?.face == .room
        let source: ForwardSource = person ? .direct : listed.map { .room(name: RoomListText.title($0.title, locale: parts.locale), access: $0.access) } ?? .unknown
        let item = [messageTimeline, self.timeline, threadCard.timeline].lazy.compactMap { $0?.displayedItem(of: event) }.first
        let body = item.map { item in
            ForwardPreviewBody(item: item, rows: PinsTabRows(
                timeline: timeline, textLayout: textLayout, media: TimelineMediaInterest(source: mediaInterest),
                people: TimelinePeoplePhotos(source: peoplePhotos), locale: parts.locale))
        }
        return ForwardSubject(
            preview: deletePreview(of: event), room: timeline.room, avatars: session.avatars, body: body, source: source,
            isPrivate: listed.map { !room || $0.access == .closed } ?? false,
            copyLink: { [weak self] in self?.pane.copyLink(to: event, in: timeline.room) },
            comment: pane.composer.map { ($0.makeComment(), parts.formatting) })
    }

    /// What leads `item`'s row in Forward…'s search: a person's avatar for their conversation, the sidebar's # or lock
    /// for any other.
    private static func forwardFace(of item: RoomListItem) -> ForwardRecipient.Face {
        if let user = item.face.person {
            return .person(user, photo: item.personAvatar)
        }
        return .room(item.access)
    }

    /// Reports a copy's result to its originating account. A retry rechecks the exact destination before submitting.
    private func submitForward(_ attempt: ForwardAttempt, in session: AccountSession, through forwarding: MessageForwarding, retry: Bool = false) {
        let locale = parts.locale
        session.ui.spawn { [weak self, weak session] ui in
            guard let self, let session else { return }
            if retry {
                let destinations: [ConversationChoice]
                do throws(CommandSubmitFailure) {
                    destinations = try await forwarding.destinations(locale: locale)
                } catch {
                    self.sayForwardFailure(.forwardFailed(error), from: attempt.source, in: session, attempt: attempt, retryThrough: forwarding)
                    return
                }
                guard ui.isLive, session.health.sending == .maySend, session.capabilities.availability(of: .sendText) == .offered,
                    destinations.contains(where: { $0.room == attempt.destination })
                else {
                    self.sayForwardFailure(.forwardDestinationUnavailable, from: attempt.source, in: session, attempt: attempt)
                    return
                }
            }
            // A retry sends the copy only: the comment went, or was said not to, with the first attempt.
            switch await forwarding.forward(attempt.event, to: attempt.destination, comment: retry ? nil : attempt.comment) {
            case .sent:
                if ui.isLive, self.session === session { self.showToast(.forwarded(destination: attempt.name)) }
            case .notForwardable:
                self.sayForwardFailure(.forwardUnreadable, from: attempt.source, in: session, attempt: attempt)
            case .failed(let failure):
                self.sayForwardFailure(.forwardFailed(failure), from: attempt.source, in: session, attempt: attempt, retryThrough: forwarding)
            }
        }
    }

    /// Leaves a single result on the source card or in the same account's sidebar, with a remedy for recoverable sends.
    private func sayForwardFailure(
        _ notice: ComposerNotice, from timeline: TimelineKey, in session: AccountSession,
        attempt: ForwardAttempt? = nil, retryThrough forwarding: MessageForwarding? = nil
    ) {
        guard session.ui.isLive else { return }
        if self.session === session, let source = forwardSource(of: timeline) {
            source.showNotice(notice)
            return
        }
        let text = attempt.map { L10n.forwardFailureWithDestination(reason: notice.text, destination: $0.name) } ?? notice.text
        let retry: (() -> Void)?
        if let attempt, let forwarding {
            retry = { [weak self, weak session] in
                guard let self, let session, self.session === session else { return }
                self.submitForward(attempt, in: session, through: forwarding, retry: true)
            }
        } else {
            retry = nil
        }
        session.health.rememberForwardFailure(id: attempt?.id ?? UUID(), text: text, retry: retry)
    }

    /// The composer of the card whose rows are `timeline`'s: the thread card's for a thread's rows, the conversation
    /// card's for its own (the main timeline, or a thread the conversation shows); nil when neither shows them now.
    private func forwardSource(of timeline: TimelineKey) -> ComposerController? {
        guard session?.surface.key == timeline.account else {
            return nil
        }
        return [threadCard.composer, pane.composer].compactMap(\.self).first {
            $0.model.room == timeline.room && $0.model.timeline == timeline.thread
        }
    }

    /// Shows `toast` over the conversation card, 12 pt above its composer (C70).
    func showToast(_ toast: Toast) {
        toasts.show(toast, bottomInset: pane.composerSurface.frame.maxY, options: shell.options.options)
    }

    /// A toast's departure after its time on screen, slept on the window's clock (`time`) in the window's `tasks`, so a
    /// test's manual clock decides when it goes; the departure cancels that sleep.
    static func toastSchedule(on tasks: ModelTasks, time: TimeSource) -> (Duration, @escaping @MainActor () -> Void) -> ToastDeparture {
        { duration, fire in
            let clock = OpenedClock.continuous(of: time)
            let departure = tasks.spawnCancellable {
                do throws(CancellationError) {
                    try await clock.sleep(for: duration)
                } catch {
                    return
                }
                fire()
            }
            return ToastDeparture { departure.cancel() }
        }
    }

    /// A toast's announcement through the window's `poster`, from `body`, the view the toasts show over: at medium
    /// priority and only while `screenReader` says VoiceOver runs (DESIGN.md 3.32.6).
    static func toastAnnouncer(_ poster: any AccessibilityPosting, screenReader: any ScreenReaderStatus, from body: NSView) -> (String) -> Void {
        { text in
            guard case .running = screenReader.state else {
                return
            }
            poster.announce(text, priority: .medium, from: body)
        }
    }

    /// Pin to Conversation or Unpin from Conversation on `event` of `timeline`; a refusal by the room's power levels, or a
    /// store that cannot record the edit, is said. Unpin asks first with Slack's "Remove pinned item" modal.
    func editPins(_ event: EventId, _ choice: PinChoice, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        if case .unpin = choice {
            let preview = pinsTab?.messagePreview(of: event) ?? deletePreview(of: event)
            ask(about: timeline.room, of: timeline.account) { reply in
                let prompt = session.ui.confirmUnpin(preview, on: window, answer: reply)
                if prompt != nil {
                    DeleteMessageModal.showing(in: window)?.card.showSender(in: timeline.room, from: session.avatars)
                }
                return prompt
            } answer: { [weak self] answer in
                if case .confirmed = answer {
                    self?.writePins(event, .unpin, in: timeline)
                }
            }
            return
        }
        writePins(event, choice, in: timeline)
    }

    /// Records the pin edit and says a refusal.
    private func writePins(_ event: EventId, _ choice: PinChoice, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let pins = session.surface.pins
        session.ui.spawn { [weak self] ui in
            let outcome =
                switch choice {
                case .pin: await pins.pin(event, in: timeline.room)
                case .unpin: await pins.unpin(event, in: timeline.room)
                }
            switch outcome {
            case .recorded: break
            case .refused: ui.inform(AppCopy.pinRefused, on: self?.window)
            case .failed: ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
            }
        }
    }
}
