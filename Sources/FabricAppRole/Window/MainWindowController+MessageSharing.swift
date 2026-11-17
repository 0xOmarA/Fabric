internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricUI
internal import FabricWork
internal import os

/// The message menu's Forward… and Pin to Conversation or Unpin from Conversation (DESIGN.md 3.8.5): Forward… asks which
/// conversation and sends a copy there through its send queue (`MessageForwarding`), then confirms it with the "Forwarded
/// to …" toast (C70), or says in the notice row of the card's composer why no copy went; Pin and Unpin apply at once with
/// no question (3.30.9), through the account's pinned-list edit (`AccountPins`, DC 13.2 and 13.3), which reads the
/// server's list first and keeps every entry it does not touch.
extension MainWindowController {
    /// Forward… on `event` of `timeline`: the chooser offers the conversations the account may send the copy to, and a
    /// copy recorded in the chosen one's send queue shows the "Forwarded to …" toast over the conversation card.
    ///
    /// A forward that sends no copy is said where it happened, never in a sheet or a toast (DESIGN 3.0): in the notice
    /// row [C56] of the composer of the card the row is on (`forwardSource(of:)`), as the composer says a send it could
    /// not record. A store that could not read the conversations to offer, read the message or record the copy says why
    /// (`ComposerNotice.forwardFailed`), as the composer's own send failure does, and no chooser opens; a message
    /// removed, or no longer readable, by the time the copy is made says so (`forwardUnreadable`). A copy the send queue
    /// later refuses shows as Not Delivered in its destination [S12]. The rows offer Forward… only while a conversation
    /// qualifies (`ForwardReachModel`); a store that read and found none (the last one went between the row's frame and
    /// the press) says so in the same notice row (`forwardNoDestination`), and no chooser opens.
    func forwardEvent(_ event: EventId, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let surface = session.surface
        let forwarding = MessageForwarding(user: surface.account.userId, readers: surface.readers, sends: surface.sends)
        let locale = parts.locale
        session.ui.spawn { [weak self] ui in
            let destinations: [ConversationChoice]
            do throws(CommandSubmitFailure) {
                destinations = try await forwarding.destinations(locale: locale)
            } catch {
                self?.say(.forwardFailed(error), from: timeline)
                return
            }
            guard !destinations.isEmpty else {
                Log.ui.notice("Forward… found no conversation to send to")
                self?.say(.forwardNoDestination, from: timeline)
                return
            }
            ui.chooseConversation(from: destinations, on: self?.window) { [weak self] choice in
                guard case .chosen(let destination) = choice else {
                    return
                }
                let name = destinations.first { $0.room == destination }?.name ?? destination.rawValue
                ui.spawn { [weak self] _ in
                    let outcome = await forwarding.forward(event, to: destination)
                    self?.report(outcome, forwardedTo: name, from: timeline)
                }
            }
        }
    }

    /// Says how the forward of a row of `timeline` to the conversation named `name` ended: the toast for a copy sent,
    /// else the reason in the notice row of the card the row is on (`say(_:from:)`).
    private func report(_ outcome: ForwardOutcome, forwardedTo name: String, from timeline: TimelineKey) {
        switch outcome {
        case .sent: showToast(.forwarded(destination: name))
        case .notForwardable: say(.forwardUnreadable, from: timeline)
        case .failed(let failure): say(.forwardFailed(failure), from: timeline)
        }
    }

    /// Shows why a forward of a row of `timeline` sent no copy in the notice row of the card the row is on. A failure
    /// whose card shows another conversation by now is only logged: no card holds the row any more.
    private func say(_ notice: ComposerNotice, from timeline: TimelineKey) {
        guard let source = forwardSource(of: timeline) else {
            Log.ui.notice("a forward that sent no copy has no card to say so in")
            return
        }
        source.showNotice(notice)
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
    /// store that cannot record the edit, is said.
    func editPins(_ event: EventId, _ choice: PinChoice, in timeline: TimelineKey) {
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
