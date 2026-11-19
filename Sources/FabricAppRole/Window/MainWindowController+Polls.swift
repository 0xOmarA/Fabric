internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricRuntime
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import os

/// Polls from the composer's poll editor (DESIGN.md C44, C57 Add menu › Poll), and their Poll Details.
extension MainWindowController {
    /// Poll Details of the poll `item` (`event` of `timeline`), springing from `anchor` (C66): who voted for each answer,
    /// read from the store now, and who has not; nothing opens while the poll hides its results or the store holds none.
    func showPollDetails(of item: TimelineItem, event: EventId, in timeline: TimelineKey, anchor: NSView?) {
        guard let session, case .poll(let poll) = item.content, poll.showsResults, let anchor else {
            return
        }
        let reading = PollDetailsReading(room: timeline.room, account: session.surface.account.userId, readers: session.surface.readers)
        let presentation = parts.presentation
        // The pictures come through the timeline the poll shows in, as its Seen by list's do.
        let owner = [messageTimeline, self.timeline, threadCard.timeline].first { anchor.isDescendant(of: $0.view) }
        let people = owner?.environment.people
        tasks.spawn { [weak self] in
            guard case .details(let list) = await reading.details(of: event), self != nil, FormKit.window(of: anchor) != nil else {
                return
            }
            let content = PollDetailsContent.content(of: poll, list: list)
            people?.wantForMenu(PollDetailsContent.photos(of: content))
            let details = PopoverListController(content: content, photos: people?.images ?? [:])
            // It names the account's people, so the account's scope holds it and dismisses it when the account leaves;
            // closing on its own (a click outside, Escape) ends that hold.
            guard let entry = session.ui.own(.pollDetails, close: { [weak details] in details?.dismiss?() }) else {
                return
            }
            details.onClose = { [weak entry] in
                if let entry, entry.isRegistered {
                    entry.end()
                }
            }
            presentation.showPollDetails(details, from: anchor)
        }
    }

    /// Starts `poll` from `composer`, placed as its text would be (a reply, a thread): the editor closes once the poll is
    /// recorded; a poll that cannot be recorded leaves the editor as it was and says so.
    func startPoll(_ poll: PollStartDraft, from composer: ComposerController) {
        guard let session, let room = composer.model.room else {
            composer.pollNotStarted()
            return
        }
        let placement = composer.model.placement
        let sends = session.pollSends
        session.ui.spawn { [weak self] ui in
            switch await sends.send(poll, in: room, placement: placement) {
            case .sent:
                composer.pollStarted()
            case .needsFullAccount(let action):
                composer.pollNotStarted()
                self?.explainNeedsFullAccount(action)
            case .notRecorded, .locationRefused, .locationFailed:
                composer.pollNotStarted()
                ui.inform(L10n.pollNotStarted(), on: self?.window)
            }
        }
    }
}
