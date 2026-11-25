internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricRuntime
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import os

/// The composer's Location (DESIGN.md C57): one position read from the account's location source, shown in a sheet with
/// a description field whose title names the conversation it goes to (and the thread, when it goes into one), and sent as an `m.location` message to the composer's
/// room only when the user confirms, placed as its text would be (its thread, or the message it answers). The sheet
/// belongs to that conversation: a position read after the window moved to another conversation or account shows
/// nothing, the window moving while the sheet shows closes it, and Send sends only while the conversation still shows.
/// A position macOS does not let Fabric read is explained with the way to System Settings › Location Services; no
/// position at all is said; neither sends anything.
extension MainWindowController {
    /// Reads one position for `composer` and shows it before anything is sent.
    func shareLocation(from composer: ComposerController) {
        // New Message's composer before its conversation exists has nowhere to send a location.
        guard let session, session.ui.isLive, let room = composer.model.room,
            showsLocationOrigin(composer, in: room, of: session.surface.key), composer.beginLocationReading()
        else {
            return
        }
        let placement = composer.model.placement
        let sends = session.locationSends
        let settings = parts.systemSettings
        let account = session.surface.key
        session.ui.spawn { [weak self, weak composer] ui in
            let reading = await sends.fix()
            await self?.positionRead(room)
            composer?.finishLocationReading()
            guard let self, let session = self.session, let composer, self.showsLocationOrigin(composer, in: room, of: account) else {
                Log.ui.notice("a location outcome after the window moved to another conversation was not shown")
                return
            }
            switch reading {
            case .fix(let fix):
                let preview = LocationPreview(fix, conversation: self.locationTarget(room, in: session), inThread: Self.goesIntoThread(placement))
                self.ask(about: room, of: account) { ui.confirmLocation(preview, on: self.window, answer: $0) } answer: { [weak self] answer in
                    guard case .send(let description) = answer else {
                        return
                    }
                    ui.spawn { ui in
                        let outcome = await sends.send(fix, description: description, in: room, placement: placement)
                        self?.locationSent(outcome, in: room, of: account, ui: ui)
                    }
                }
            case .needsFullAccount(let action):
                self.explainNeedsFullAccount(action)
            case .refused:
                let question = Confirmation(message: L10n.locationRefusedTitle(), detail: L10n.locationRefusedDetail(), confirmTitle: L10n.locationOpenSettings())
                self.ask(about: room, of: account) { ui.confirm(question, on: self.window, answer: $0) } answer: { answer in
                    if answer == .confirmed {
                        settings.open(.locationPrivacy)
                    }
                }
            case .failed:
                self.showLocationFailure(L10n.locationUnavailable(), in: room, of: account, ui: ui)
            }
        }
    }

    /// The permission request belongs to the same main or thread composer that started it.
    private func showsLocationOrigin(_ composer: ComposerController, in room: RoomId, of account: AccountKey) -> Bool {
        shows(room, of: account) && (pane.composer === composer || threadCard.composer === composer)
    }

    /// The name of `room` as the Location sheet says where the position goes: the shown conversation's name.
    private func locationTarget(_ room: RoomId, in session: AccountSession) -> String {
        shownFacts.flatMap { $0.room == room ? conversationName(of: room, facts: $0, in: session) : nil } ?? L10n.roomTitleUnnamed()
    }

    /// Whether a position placed at `placement` goes into a thread: a new message of a thread, or an answer inside one.
    private static func goesIntoThread(_ placement: MessagePlacement) -> Bool {
        switch placement {
        case .thread, .reply(_, .thread): true
        case .main, .reply(_, .main): false
        }
    }

    /// Keeps the failure message with the originating room until the user dismisses it or navigates away.
    private func showLocationFailure(_ message: String, in room: RoomId, of account: AccountKey, ui: AccountUIScope) {
        ask(about: room, of: account) { (_: @escaping @MainActor (PromptAnswer) -> Void) in
            ui.inform(message, on: window)
        } answer: { _ in }
    }

    /// Records a send's completion and keeps any recovery message in the same conversation.
    private func locationSent(_ outcome: PlacedSendOutcome, in room: RoomId, of account: AccountKey, ui: AccountUIScope) {
        guard outcome == .sent || shows(room, of: account) else { return }
        switch outcome {
        case .sent:
            statistics.locationsSent += 1
        case .needsFullAccount(let action):
            explainNeedsFullAccount(action)
        case .locationRefused, .locationFailed:
            showLocationFailure(L10n.locationUnavailable(), in: room, of: account, ui: ui)
        case .notRecorded:
            Log.ui.error("a location's message could not be recorded")
            showLocationFailure(L10n.locationNotRecorded(), in: room, of: account, ui: ui)
        }
    }
}
