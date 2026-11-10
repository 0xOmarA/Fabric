internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricUI

/// The message menu's Forward… and Pin to Conversation or Unpin from Conversation (DESIGN.md 3.8.5): Forward… asks which
/// conversation and sends a copy there through its send queue (`MessageForwarding`); Pin and Unpin apply at once with no
/// question (3.30.9), through the account's pinned-list edit (`AccountPins`, DC 13.2 and 13.3), which reads the server's
/// list first and keeps every entry it does not touch.
extension MainWindowController {
    /// Forward… on `event` of `timeline`: the chooser offers the conversations the account may send the copy to; with
    /// none, or a message whose content cannot be read now, a sheet says so.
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
                ui.inform(AppCopy.forwardNoDestination, on: self?.window)
                return
            }
            ui.chooseConversation(from: destinations, on: self?.window) { [weak self] choice in
                guard case .chosen(let destination) = choice else {
                    return
                }
                ui.spawn { [weak self] ui in
                    switch await forwarding.forward(event, to: destination) {
                    case .sent: break
                    case .notForwardable: ui.inform(AppCopy.forwardNotForwardable, on: self?.window)
                    case .failed: ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
                    }
                }
            }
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
