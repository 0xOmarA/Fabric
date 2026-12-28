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
    /// Preserve input order even when two controls are pressed in one turn, or while the first vote is
    /// being recorded. Only the account receiving the presses can submit them.
    func changeVote(_ press: RoomActions.PollPress, on event: EventId, poll: PollItem, in room: RoomId, session: AccountSession) {
        let start = session.pollPresses[event] == nil
        session.pollPresses[event, default: []].append(press)
        guard start else { return }
        session.ui.spawn { [weak self, weak session] ui in
            guard let session else { return }
            defer { session.pollPresses[event] = nil }
            while ui.isLive, let changes = session.pollPresses[event], !changes.isEmpty {
                session.pollPresses[event] = []
                do {
                    try await session.actions.changeVote(on: event, in: room, poll: poll, presses: changes)
                } catch {
                    Log.ui.error("a vote could not be recorded: \(cases: error)")
                    ui.inform(L10n.pollNotRecorded(), on: self?.window)
                    return
                }
            }
        }
    }

    /// Opens Poll Details at the selected result before reading its current voters from the store.
    func showPollDetails(of item: TimelineItem, event: EventId, in timeline: TimelineKey, anchor: NSView?) {
        guard let session, session.surface.key == timeline.account, case .poll(let poll) = item.content, poll.showsResults, let anchor else {
            return
        }
        let owner = [messageTimeline, self.timeline, threadCard.timeline].first {
            $0.isViewLoaded && anchor.isDescendant(of: $0.view)
        }
        guard Self.isPollDetailsAnchor(anchor, in: owner, timeline: timeline, item: item.id) else {
            return
        }
        let run = PollDetailsRequest(
            reading: PollDetailsReading(room: timeline.room, account: session.surface.account.userId, readers: session.surface.readers),
            event: event, poll: poll, clock: OpenedClock.continuous(of: parts.time),
            appearance: DesignAppearance(anchor.effectiveAppearance, contrast: parts.displayOptions.options.contrast))
        let details = PopoverListController(content: run.shell, avatars: session.avatars)
        guard let entry = session.ui.own(.pollDetails, close: { [weak details] in details?.dismiss?() }) else {
            return
        }
        details.onClose = { [weak entry] in entry?.end() }
        parts.presentation.showPollDetails(details, from: anchor)
        readPollDetails(run, with: details, in: session, while: entry) { [weak self, weak session, weak anchor, weak owner] in
            guard let self, let session, self.session === session, let anchor else { return false }
            return Self.isPollDetailsAnchor(anchor, in: owner, timeline: timeline, item: item.id)
        }
    }

    /// An anchor that has scrolled away or now belongs to a reused row cannot show the previous item's details.
    private static func isPollDetailsAnchor(_ anchor: NSView, in owner: TimelineViewController?, timeline: TimelineKey, item: TimelineRowID) -> Bool {
        guard FormKit.window(of: anchor) != nil, !anchor.isHiddenOrHasHiddenAncestor else { return false }
        guard let owner else { return true }
        guard owner.model?.key == timeline, let row = owner.shownRowView(of: item) as? TimelineRowView,
            row.item?.id == item, case .poll(let poll)? = row.item?.content, poll.showsResults
        else { return false }
        return anchor === row || anchor.isDescendant(of: row)
    }

    /// Reads one attempt. If it is slow, the same shell shows the loading indicator after its grace.
    private func readPollDetails(
        _ run: PollDetailsRequest, with details: PopoverListController, in session: AccountSession, while entry: AccountPresentation,
        anchorIsCurrent: @escaping @MainActor @Sendable () -> Bool
    ) {
        guard entry.isRegistered, anchorIsCurrent() else {
            details.dismiss?()
            return
        }
        details.show(run.shell)
        let deadline = run.clock.now.advanced(by: MotionToken.loadingDelay.duration)
        let loading = tasks.spawnCancellable { [weak details, weak entry] in
            guard (try? await run.clock.sleep(until: deadline)) != nil, entry?.isRegistered == true, anchorIsCurrent() else { return }
            details?.show(run.shell, feedback: PollDetailsContent.loading(in: run.appearance))
        }
        session.ui.spawn { [weak self, weak session, weak details, weak entry] ui in
            let result = await run.reading.details(of: run.event)
            loading.cancel()
            guard ui.isLive, let details, let entry, entry.isRegistered else { return }
            guard anchorIsCurrent() else {
                details.dismiss?()
                return
            }
            switch result {
            case .details(let list):
                details.show(PollDetailsContent.content(of: run.poll, list: list))
            case .unknown:
                details.show(run.shell, feedback: PollDetailsContent.empty(in: run.appearance))
            case .failed:
                let body = PollDetailsContent.failed(in: run.appearance) { [weak self, weak session, weak details, weak entry] in
                    guard let self, let session, let details, let entry else { return }
                    self.readPollDetails(run, with: details, in: session, while: entry, anchorIsCurrent: anchorIsCurrent)
                }
                details.show(run.shell, feedback: body)
            }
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

/// The result and anchor of a Poll Details attempt survive an explicit retry.
private struct PollDetailsRequest {
    /// Reads the current poll from the selected account's store.
    let reading: PollDetailsReading
    /// The poll whose details are requested.
    let event: EventId
    /// The card supplying the answer text and order.
    let poll: PollItem
    /// The clock used for the loading grace.
    let clock: OpenedClock
    /// The contrast and appearance of the anchor when the popover opened.
    let appearance: DesignAppearance

    /// A title-only list while the read is in its loading grace.
    var shell: PopoverListContent {
        PopoverListContent(title: L10n.pollDetailsTitle(), groups: [])
    }
}
