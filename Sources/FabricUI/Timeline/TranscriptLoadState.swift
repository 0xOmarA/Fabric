internal import AppKit
internal import FabricComponents
internal import FabricCore
package import FabricPresentation
internal import FabricStrings

/// What a conversation's transcript says while it shows no row (owner, 2026-11-22: conversations opened empty with no
/// sign that anything was loading). A transcript with rows says nothing here: an empty stretch inside the rows is the
/// gap row's to explain. The thread card says its own (`ThreadPanelState`), and a linked message's status speaks for the
/// transcript while it shows.
nonisolated package enum TranscriptLoadState: Sendable, Equatable {
    /// Nothing to say.
    case hidden
    /// Its messages are being read or fetched, or it waits for the first ones to arrive.
    case waiting
    /// Reading or fetching them failed; Retry asks again.
    case failed

    /// The state of a transcript in `slot` that shows a row when `showsRows`, while a linked message's status shows when
    /// `jumping`, whose model says `older` of the rows before its window, and to which messages may still arrive by sync
    /// when `arrivals` (the account is a member).
    package static func of(slot: TimelineSlot, showsRows: Bool, jumping: Bool, older: OlderRows, arrivals: Bool = true) -> TranscriptLoadState {
        if case .thread = slot {
            return .hidden
        }
        guard !showsRows, !jumping else {
            return .hidden
        }
        switch older {
        case .failed: return .failed
        case .coming: return .waiting
        case .none: return arrivals ? .waiting : .hidden
        }
    }
}

extension TimelineViewController {
    /// Shows what the transcript says while it has no row (`TranscriptLoadState`): the failure at once, the waiting line
    /// after C38's clear first 150 ms, or nothing.
    func updateLoadState(of model: TimelineModel) {
        let state = TranscriptLoadState.of(
            slot: environment.slot, showsRows: !displayed.isEmpty, jumping: (loadedJumpStatus?.status ?? .hidden) != .hidden, older: model.olderRows,
            arrivals: expectsArrivals && !model.showsOnlyHiddenActivity)
        // Local room switches suppress the opening indicator. Once a join is
        // confirmed the empty transcript can be waiting on a real network trip.
        let wanted = state == .waiting && !showsOpeningIndicator && !model.awaitsFirstHistory ? .hidden : state
        guard wanted != wantedLoadState else {
            return
        }
        wantedLoadState = wanted
        loadStateDelay.cancelAll()
        switch wanted {
        case .hidden:
            loadState.hide()
        case .failed:
            let retry = StateAction(title: L10n.timelineJumpTryAgain()) { [weak self] in
                self?.retryLoad()
            }
            loadState.showFailure(
                makeInlineRetryNotice(sentence: L10n.timelineGapFailureReason(), retry: retry, appearance: DesignAppearance(view.effectiveAppearance)))
        case .waiting:
            guard let time = environment.animationTime else {
                loadState.showWaiting(L10n.timelineGapLoading())
                return
            }
            loadState.hide()
            let clock = OpenedClock.continuous(of: time)
            loadStateDelay.spawn(tracked: time.activity, "timeline.loadState") { [weak self] in
                guard (try? await clock.sleep(for: MotionToken.loadingDelay.duration)) != nil, let self, self.wantedLoadState == .waiting else {
                    return
                }
                self.loadState.showWaiting(L10n.timelineGapLoading())
            }
        }
    }

    /// Retry under messages that could not be loaded: asks the model for them once more.
    func retryLoad() {
        model?.retryOlder()
        requestFrame()
    }
}
