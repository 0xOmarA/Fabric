internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricUI
internal import os

/// The message menu's Forward… and Pin to Conversation or Unpin from Conversation (DESIGN.md 3.8.5): Forward… asks which
/// conversation and sends a copy there through its send queue (`MessageForwarding`), then confirms it with the "Forwarded
/// to …" toast (C70); Pin and Unpin apply at once with no question (3.30.9), through the account's pinned-list edit
/// (`AccountPins`, DC 13.2 and 13.3), which reads the server's list first and keeps every entry it does not touch.
extension MainWindowController {
    /// Forward… on `event` of `timeline`: the chooser offers the conversations the account may send the copy to, and a
    /// copy recorded in the chosen one's send queue shows the "Forwarded to …" toast over the conversation card.
    ///
    /// Nothing else is said, never in a sheet (DESIGN 3.0: errors show where they happen). The rows offer Forward… only
    /// while a conversation qualifies (`ForwardReachModel`), so an empty chooser means the last one went between the
    /// row's frame and the press, and nothing is asked. A copy the send queue later refuses shows as Not Delivered in its
    /// destination [S12]. A message that cannot be read any more was removed or lost its keys, which its own row shows;
    /// a store that cannot be read or written is the account's storage health (3.20), which the health card shows.
    func forwardEvent(_ event: EventId, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let surface = session.surface
        let forwarding = MessageForwarding(user: surface.account.userId, readers: surface.readers, sends: surface.sends)
        let locale = parts.locale
        session.ui.spawn { [weak self] ui in
            let destinations = await forwarding.destinations(locale: locale)
            guard !destinations.isEmpty else {
                Log.ui.notice("Forward… found no conversation to send to")
                return
            }
            ui.chooseConversation(from: destinations, on: self?.window) { [weak self] choice in
                guard case .chosen(let destination) = choice else {
                    return
                }
                let name = destinations.first { $0.room == destination }?.name ?? destination.rawValue
                ui.spawn { [weak self] _ in
                    switch await forwarding.forward(event, to: destination) {
                    case .sent: self?.showToast(.forwarded(destination: name))
                    case .notForwardable: Log.ui.notice("a forwarded message could not be read any more")
                    case .failed: break
                    }
                }
            }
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

    /// A toast's announcement through the window's `poster`, from `body`, the view the toasts show over.
    static func toastAnnouncer(_ poster: any AccessibilityPosting, from body: NSView) -> (String) -> Void {
        { text in poster.announce(text, from: body) }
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
