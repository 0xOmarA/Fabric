internal import AppKit
internal import FabricAccount
internal import FabricComponents
internal import FabricCore
internal import FabricE2EE
internal import FabricPresentation
internal import FabricStore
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
        /// The original event or the specific replacement the user reviewed.
        let revision: EventId
        /// The source timeline, which may have since closed.
        let source: TimelineKey
        /// The exact room the user chose.
        let destination: RoomId
        let mark: SearchRoomMark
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
    func forwardEvent(_ event: EventId, in timeline: TimelineKey, showing file: MediaItem? = nil) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let surface = session.surface
        let forwarding = MessageForwarding(user: surface.account.userId, readers: surface.readers, sends: surface.sends)
        let locale = parts.locale
        let own = OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key)
        let formatter = TimeFormatter(calendar: .autoupdatingCurrent, locale: locale)
        // The displayed message can fill the card immediately. The store
        // still decides which copy, if any, may be forwarded.
        let visible: TimelineItem?
        if let file, file.id == event {
            visible = TimelineItem(id: .item(.event(event)), content: .media(file))
        } else if let list = timelineController(showing: timeline), !list.view.isHiddenOrHasHiddenAncestor {
            visible = TimelineItem.row(.item(.event(event)), in: list.displayed)
        } else {
            visible = nil
        }
        let request = ForwardRequest(forwardSubject(of: event, item: visible, in: timeline, origin: nil, session: session, preparing: true))
        var revision: EventId?
        var choices: [ConversationChoice] = []
        let answer: @MainActor (ConversationAnswer) -> Void = { [weak self, weak session] choice in
            let picked: (room: RoomId, comment: FirstMessage?)? =
                switch choice {
                case .chosen(let room): (room, nil)
                case .chosenWithComment(let room, let comment): (room, comment)
                case .cancelled: nil
                }
            guard let self, let session, let picked, let revision, let index = choices.firstIndex(where: { $0.room == picked.room }) else {
                return
            }
            let name = ConversationChoice.display(choices)[index].menuTitle
            let mark: SearchRoomMark = switch choices[index].face {
            case .person(let user, _): .person(user)
            case .room(let access): access == .open ? .publicRoom : .privateRoom
            }
            var attempt = ForwardAttempt(event: event, revision: revision, source: timeline, destination: picked.room, mark: mark, name: name)
            attempt.comment = picked.comment
            self.submitForward(attempt, in: session, through: forwarding)
        }
        guard let prompt = session.ui.chooseConversation(request, on: window, answer: answer) else { return }
        session.ui.spawn { [weak self, weak session] ui in
            guard let self, let session, prompt.isShown else { return }
            let kinds: Set<InputKind> = [.relations, .redactions, .decryption, .outgoing, .accountData]
            let changes = surface.feed.subscribe(kinds)
            let destinations: [ConversationChoice]
            let original: ForwardMessagePreview
            do throws(CommandSubmitFailure) {
                destinations = try await forwarding.destinations(locale: locale)
                guard prompt.isShown, ui.isLive, self.session === session else { return }
                guard !destinations.isEmpty else {
                    prompt.dismiss()
                    self.sayForwardFailure(.forwardNoDestination, from: timeline, in: session)
                    return
                }
                guard let read = try await forwarding.preview(event, room: timeline.room, own: own, formatter: formatter) else {
                    guard prompt.isShown else { return }
                    prompt.dismiss()
                    self.sayForwardFailure(.forwardUnreadable, from: timeline, in: session)
                    return
                }
                original = read
            } catch {
                guard prompt.isShown else { return }
                prompt.dismiss()
                self.sayForwardFailure(.forwardFailed(error), from: timeline, in: session)
                return
            }
            guard self.session === session, ui.isLive, prompt.isShown else { return }
            let presence = Self.ownPresence(of: session)
            choices = destinations.filter(\.own)
            for index in choices.indices { choices[index].presence = presence }
            // A handoff often returns to the conversation we just left.
            // Only already eligible destinations can take these places.
            let recent = self.histories[timeline.account]?.recent.filter { $0 != timeline.room }.prefix(4) ?? []
            for room in recent {
                if let match = destinations.first(where: { $0.room == room && !$0.own }) { choices.append(match) }
            }
            choices += destinations.filter { !$0.own && !recent.contains($0.room) }
            let origin = choices.first { $0.room == timeline.room }
            revision = original.revision
            let message = self.forwardSubject(of: event, item: original.item, in: timeline, origin: origin, session: session)
            request.ready(choices, message)
            guard prompt.isShown, let modal = ForwardMessageModal.showing(in: self.window) else { return }
            let watch = self.tasks.spawnCancellable { [weak self, weak session, weak modal] in
                for await _ in changes.wakeups {
                    guard changes.drain().contains(where: { ChangeMatch.touches($0.changes, kinds: kinds, room: timeline.room) }) else { continue }
                    let current = try? await forwarding.preview(event, room: timeline.room, own: own, formatter: formatter)
                    guard let self, let session, self.session === session, let modal, modal.isShown else { return }
                    guard current?.revision != revision else { continue }
                    revision = current?.revision
                    modal.card.refreshMessage(current.map {
                        self.forwardSubject(of: event, item: $0.item, in: timeline, origin: origin, session: session)
                    })
                }
            }
            prompt.whenGone { watch.cancel() }
        }
    }

    /// What Forward…'s modal shows of `event` of `timeline`: its sender, time and body as the transcript draws it, where
    /// it was sent ("Direct Message" for a person's conversation), whether Slack calls it private, and Copy Link.
    private func forwardSubject(
        of event: EventId, item: TimelineItem?, in timeline: TimelineKey, origin: ConversationChoice?, session: AccountSession,
        preparing: Bool = false
    ) -> ForwardSubject {
        let source: ForwardSource
        if let origin {
            switch origin.face {
            case .person: source = .direct
            case .room(let access): source = .room(name: origin.name, access: access)
            }
        } else if let listed = session.listModel.content.items.first(where: { $0.id == timeline.room }) {
            source = listed.face.person != nil ? .direct : .room(name: RoomListText.title(listed.title, locale: parts.locale), access: listed.access)
        } else {
            source = .unknown
        }
        let isPrivate = if case .room(_, .open) = source { false } else { true }
        let body = item.map { value in
            ForwardPreviewBody(item: value, rows: PinsTabRows(
                timeline: timeline, textLayout: textLayout, media: TimelineMediaInterest(source: mediaInterest),
                people: TimelinePeoplePhotos(source: peoplePhotos), locale: parts.locale), cachedOnly: preparing)
        }
        let preview = item.flatMap { self.timeline.messagePreview(for: $0) }
            ?? MessagePreview(sender: "", senderID: "", time: "", text: "")
        return ForwardSubject(
            preview: preview, room: timeline.room, avatars: session.avatars, body: body, source: source,
            isPrivate: isPrivate, own: session.surface.account.userId,
            copyLink: preparing ? nil : { [weak self] in self?.pane.copyLink(to: event, in: timeline.room) },
            comment: preparing ? pane.composer.map { ($0.makeComment(), parts.formatting) } : nil)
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
            switch await forwarding.forward(attempt.event, revision: attempt.revision, to: attempt.destination, comment: retry ? nil : attempt.comment) {
            case .sent:
                guard ui.isLive, self.session === session else { return }
                let room = attempt.destination, mark = attempt.mark
                self.showToast(.forwarded(destination: attempt.name)) { [weak self, weak session] in
                    guard let self, let session, self.session === session, session.ui.isLive, session.drawsInWindow else { return }
                    closeSearch(restore: false)
                    openPickedRoom(room, mark: mark, in: session)
                }
            case .notForwardable:
                self.sayForwardFailure(.forwardUnreadable, from: attempt.source, in: session, attempt: attempt)
            case .changed:
                self.sayForwardFailure(.forwardChanged, from: attempt.source, in: session, attempt: attempt)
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

    /// Keep feedback about a changed message clear of the wording the person needs to reread.
    func showToast(_ toast: Toast, avoiding event: EventId? = nil, follow: (() -> Void)? = nil) {
        var bottom = pane.composerSurface.frame.maxY
        if let event, let row = timeline.shownRowView(of: .item(.event(event))), row.isDescendant(of: pane.body) {
            let occupied = row.convert(row.bounds, to: pane.body)
            let space = ToastView.aboveComposer + ToastView.height
            if occupied.minY < bottom + space, occupied.maxY + space <= pane.body.bounds.maxY {
                bottom = max(bottom, occupied.maxY)
            }
        }
        let band: ToolbarBandView? = switch toast {
        case .linkCopied, .messageLinkCopied, .codeCopied, .fileSaved, .forwarded, .resumeInNewMessage: toolbar.band
        default: nil
        }
        toasts.show(toast, bottomInset: bottom, options: shell.options.options, band: band, follow: follow)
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
                let prompt = session.ui.confirmMessage(preview, words: .unpin, on: window, answer: reply)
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
