internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricPlatform
internal import FabricPresentation
internal import FabricUI

/// The picture of the conversation pane the window lays over it while it switches conversations (the owner's report of
/// 2026-11-18, "the app seems to be full of these flickers"): the conversation shown before stays whole on screen, its
/// header over its rows over its composer, until the next one's header facts are read and its list draws its first
/// rows; then the picture goes and both show in the same turn. Before, the list emptied at once and the header followed
/// when its facts were read: a frame of an empty conversation under the old header, then one under the new.
final class PaneCurtain {
    /// The conversation whose header and rows lift it.
    var room: RoomId
    /// The picture, over the conversation pane.
    let view: ConversationTransitionCover
    /// The bound past which it goes whatever is read (`MainWindowController.paneCurtainBound`).
    var bound: ModelTask
    /// Whether it holds a search result's preview while the next chosen result gets ready (`lowerSearchCurtain()`).
    var opensResult = false
    /// The chosen result's timeline, whose first screen lifts it; none until the result is shown.
    weak var model: TimelineModel?
    /// The chosen result's composer, whose draft read lifts it.
    weak var composer: ComposerController?
    /// The sidebar's picture from before a scope switch, lifted with it.
    var sides: [ConversationTransitionCover] = []
    /// Whether the rail keeps the selection it had before a scope switch until the lift, its badges and hover live.
    var holdsRail = false

    /// A curtain waiting for `room`.
    init(room: RoomId, view: ConversationTransitionCover, bound: ModelTask) {
        self.room = room
        self.view = view
        self.bound = bound
    }
}

/// The cover carries the previous room's recorded rows while its picture is in the window (B41).
final class PaneCurtainView: ConversationTransitionCover, SuiteRowsPicture {
    /// Rows read when the image was taken, if the recorder was active.
    var pictured: [[String: Any]] = []
}

extension MainWindowController {
    /// How long the picture may stay at most: a read slower than this shows what is there rather than hold the
    /// conversation shown before any longer.
    static let paneCurtainBound = Duration.milliseconds(500)

    /// Lays the picture of the conversation pane over it as the window switches from the conversation it shows, with its
    /// rows, to `room`; nothing when nothing was shown, the same conversation is shown again, or the list showed no row.
    /// A picture already up stays (the conversation before the last switch), now waiting for `room`.
    func lowerPaneCurtain(switchingTo room: RoomId?) {
        guard !showsActivityFeedOnly, let room, let before = shownFacts?.room, before != room, !timeline.displayed.isEmpty else {
            return
        }
        if let curtain = paneCurtain {
            curtain.room = room
            return
        }
        guard let view = pictureConversationPane() else {
            return
        }
        // The list keeps the conversation the picture shows selected until the next one shows (Motion rule 4).
        session?.list.holdSelectionLook(on: before)
        paneCurtain = PaneCurtain(room: room, view: view, bound: curtainBound(Self.paneCurtainBound))
    }

    /// Lays a picture of the conversation pane as it shows now over it, taking pointer, keys and accessibility from it.
    private func pictureConversationPane() -> PaneCurtainView? {
        let pane = conversationCard.view
        guard pane.bounds.width > 0, pane.bounds.height > 0, let picture = pane.bitmapImageRepForCachingDisplay(in: pane.bounds) else {
            return nil
        }
        // The pinned date's glass is not drawn by cacheDisplay: it is painted as its opaque capsule for the picture.
        timeline.stickyDate.paintingOpaque {
            pane.cacheDisplay(in: pane.bounds, to: picture)
        }
        let image = NSImage(size: pane.bounds.size)
        image.addRepresentation(picture)
        let appearance = DesignAppearance(pane.effectiveAppearance, contrast: shell.options.options.contrast)
        let backing = FabricColor.resolved(.cardBackground, in: appearance).color
        let view = PaneCurtainView(frame: pane.bounds, backing: backing)
        if SuiteRows.isRecording, let window {
            view.pictured = SuiteRows.rows(under: pane, in: window)
        }
        view.image = image
        view.cover(pane, in: window)
        (window as? ShellWindow)?.conversationCover = view
        return view
    }

    /// The sidebar's picture, the split's layout and the rail's selection before a scope switch applies its rows; nil with nothing to hold.
    func holdScopeSwitchStart() -> ScopeSwitchHold? {
        guard paneCurtain?.sides.isEmpty != false, shownFacts?.room != nil, !timeline.displayed.isEmpty,
              let sidebar = pictureInPlace(shell.listPane.view) else {
            return nil
        }
        return ScopeSwitchHold(sidebar: sidebar, railTab: shell.rail.chosenTab, railSpace: session?.rail.chosen, directMessagesLayout: split.directMessagesLayout)
    }

    /// Under a lowered curtain, the sidebar shows its picture, the split its layout and the rail its old selection, live, until the lift.
    func holdWithCurtain(_ hold: ScopeSwitchHold?) {
        guard let hold, let curtain = paneCurtain, curtain.sides.isEmpty else {
            // With no curtain to wait for, the layout the switch held back applies now.
            if hold != nil { followSidebarPalette() }
            return
        }
        // DMs widens the list pane; its width waits for the lift too, as the pictures were taken at the old one.
        split.showDirectMessagesLayout(hold.directMessagesLayout)
        split.view.layoutSubtreeIfNeeded()
        hold.sidebar.frame = shell.listPane.view.bounds
        hold.sidebar.cover(shell.listPane.view, in: window)
        curtain.sides = [hold.sidebar]
        shell.rail.choose(hold.railTab)
        session?.rail.mark(hold.railSpace)
        curtain.holdsRail = true
    }

    /// The rail and the split take the selection and layout of what the window shows now, unless a lock chose none meanwhile.
    private func releaseRail() {
        guard let session, !shell.rail.isLocked else {
            return
        }
        shell.rail.choose(session.railSelection.tab)
        session.markChosenSpace()
        followSidebarPalette()
    }

    /// A picture of `view` as the window draws it, with what shows through it, sized to cover it.
    private func pictureInPlace(_ view: NSView) -> ConversationTransitionCover? {
        guard let host = window?.contentView, view.bounds.width > 0, view.bounds.height > 0 else {
            return nil
        }
        let rect = view.convert(view.bounds, to: host)
        guard let picture = host.bitmapImageRepForCachingDisplay(in: rect) else {
            return nil
        }
        host.cacheDisplay(in: rect, to: picture)
        let image = NSImage(size: rect.size)
        image.addRepresentation(picture)
        let cover = ConversationTransitionCover(frame: view.bounds, backing: .clear)
        cover.image = image
        return cover
    }

    /// A curtain's bound on the window's clock, past which it lifts whatever is read.
    private func curtainBound(_ bound: Duration) -> ModelTask {
        let clock = OpenedClock.continuous(of: parts.time)
        return tasks.spawnCancellable { [weak self] in
            do throws(CancellationError) {
                try await clock.sleep(for: bound)
            } catch {
                return
            }
            self?.liftPaneCurtain()
        }
    }

    /// Lifts the picture once the conversation it waits for is ready to show whole: its header facts read and its list's
    /// first screen whole (`TimelineViewController.firstScreenWhole`: its first rows, and nothing still on its way to the
    /// top of a short conversation); the picture's bound lifts it anyway.
    func liftPaneCurtainIfReady() {
        revealActivityDetailIfReady()
        revealChosenResultIfReady()
        guard let curtain = paneCurtain, session?.shownRoom == curtain.room, shownFacts?.room == curtain.room, timeline.model?.room == curtain.room,
            timeline.firstScreenWhole
        else {
            return
        }
        if curtain.opensResult {
            guard let model = curtain.model, timeline.model === model, curtain.composer?.draftRestored != false else {
                return
            }
        }
        liftPaneCurtain()
    }

    /// How long a search result's preview, or the results alone, may stay at most while the chosen result gets ready.
    package static let searchCurtainBound = Duration.milliseconds(250)

    /// Pictures the preview beside the results as another result is chosen, until the chosen one can show whole; a
    /// picture already up stays, for this choice now.
    func lowerSearchCurtain(for room: RoomId) {
        if let curtain = paneCurtain {
            curtain.room = room
        } else if let view = pictureConversationPane() {
            paneCurtain = PaneCurtain(room: room, view: view, bound: curtainBound(Self.searchCurtainBound))
        }
        guard let curtain = paneCurtain else {
            return
        }
        curtain.opensResult = true
        curtain.model = nil
        curtain.composer = nil
        curtain.bound.cancel()
        curtain.bound = curtainBound(Self.searchCurtainBound)
    }

    /// The chosen result shows under the picture: a read window draws its first screen now, and the picture lifts once it and the draft are in.
    func awaitSearchResult() {
        guard let curtain = paneCurtain, curtain.opensResult, let room = session?.shownRoom, let model = timeline.model else {
            return
        }
        curtain.room = room
        curtain.model = model
        curtain.composer = pane.composer
        followFirstScreen(of: model)
        window?.contentView?.layoutSubtreeIfNeeded()
        if case .loading = model.content {} else {
            timeline.drawNow()
        }
        liftPaneCurtainIfReady()
    }

    /// Looks again whenever `model`'s read or the shown composer's draft read lands.
    func followFirstScreen(of model: TimelineModel) {
        model.contentApplied = { [weak self] in
            self?.liftPaneCurtainIfReady()
        }
        pane.composer?.draftRestoredChanged = { [weak self] in
            self?.liftPaneCurtainIfReady()
        }
    }

    /// Holds the chosen result's conversation out of the window, the results alone as they were, until it can show
    /// whole: its first read and draft read in, and its facts.
    func holdChosenResult(_ flash: SearchResultFlash?) {
        guard let search, let room = session?.shownRoom, let model = timeline.model else {
            return
        }
        search.waitingReveal?.bound.cancel()
        let clock = OpenedClock.continuous(of: parts.time)
        let bound = tasks.spawnCancellable { [weak self] in
            do throws(CancellationError) {
                try await clock.sleep(for: Self.searchCurtainBound)
            } catch {
                return
            }
            self?.revealChosenResult()
        }
        search.waitingReveal = SearchReveal(room: room, model: model, composer: pane.composer, flash: flash, bound: bound)
        followFirstScreen(of: model)
        revealChosenResultIfReady()
    }

    /// Shows the held result once its first read, its draft read and its facts are in.
    private func revealChosenResultIfReady() {
        guard let reveal = search?.waitingReveal, let model = reveal.model, timeline.model === model, session?.shownRoom == reveal.room else {
            return
        }
        if case .loading = model.content {
            return
        }
        guard shownFacts?.room == reveal.room, reveal.composer?.draftRestored != false else {
            return
        }
        revealChosenResult()
    }

    /// Lays the held result's conversation out beside the results (in their place below 980 pt) and draws its first
    /// screen, centred on the result, in the turn it shows.
    func revealChosenResult() {
        guard let search, let reveal = search.waitingReveal else {
            return
        }
        search.waitingReveal = nil
        reveal.bound.cancel()
        guard search.isOpen, let model = reveal.model, timeline.model === model else {
            return
        }
        search.presenter.chose(true, windowWidth: window?.frame.width ?? 0)
        if let flash = reveal.flash {
            timeline.flashSearchResult(flash.event, marks: flash.marks)
        }
        window?.contentView?.layoutSubtreeIfNeeded()
        if case .loading = model.content {} else {
            timeline.drawNow()
        }
        refreshNavigation()
    }

    /// Drops a held result or a preview's picture: the results closed or changed their arrangement.
    func liftSearchCurtain() {
        search?.waitingReveal?.bound.cancel()
        search?.waitingReveal = nil
        if paneCurtain?.opensResult == true {
            liftPaneCurtain()
        }
    }

    /// Lifts the picture now.
    func liftPaneCurtain() {
        guard let curtain = paneCurtain else {
            return
        }
        paneCurtain = nil
        curtain.bound.cancel()
        (window as? ShellWindow)?.conversationCover = nil
        curtain.view.lift()
        for side in curtain.sides { side.lift() }
        if curtain.holdsRail { releaseRail() }
        session?.list.releaseSelectionLook()
        parts.recording.record(.paneShown(room: curtain.room, rows: timeline.displayed.count, loading: timeline.drawsLoading, .now()))
    }

    /// Whether the picture of the conversation shown before covers the pane now (tests).
    package var paneCurtainShows: Bool {
        paneCurtain != nil
    }
}

/// What a scope switch holds until the pane curtain lifts: the sidebar's picture and the rail's selection before it.
struct ScopeSwitchHold {
    /// The sidebar as it was drawn.
    let sidebar: ConversationTransitionCover
    /// The rail tab lit before.
    let railTab: RailTab?
    /// The space ringed before.
    let railSpace: RoomId?
    /// Whether the split had the DMs layout before.
    let directMessagesLayout: Bool
}
