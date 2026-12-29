package import AppKit
package import FabricComponents
package import AVKit
internal import FabricAPI
internal import FabricCallMedia
package import FabricCore
internal import FabricMedia
package import FabricPresentation
internal import FabricStrings

/// What the window gives the media viewer: the picture each row already draws, the original on request, the actions
/// that act on a picture, and whether a call is connected.
@MainActor
package protocol MediaViewerSource: AnyObject {
    /// The picture the row of `item` draws now (its thumbnail), shown at once while the original loads; nil when no row
    /// draws one.
    func preview(of item: MediaViewerItem) -> CGImage?
    /// The original of `item`, fetched at the person's priority, with `progress` told how far it has come; the caller
    /// closes the file.
    func original(of item: MediaViewerItem, progress: @escaping @MainActor (MediaViewerProgress) -> Void) async -> Result<OpenedFile, MediaOpenFailure>
    /// Performs `action` on `item`, from `control`.
    func perform(_ action: MediaViewerAction, on item: MediaViewerItem, from control: NSView)
    /// Whether the window can carry `action` out at all: a control it cannot honour is not shown.
    func offers(_ action: MediaViewerAction) -> Bool
    /// Whether a call is connected now, so a video opens paused.
    var callConnected: Bool { get }
    /// The player of the video file at `url` (tests give one that records and never plays).
    func player(for url: URL) -> any MediaViewerPlayer
    /// The Share item over `item`'s original (its submenu holds the system's services); nil where the window cannot
    /// share, and then the viewer shows no Share.
    func shareItem(for item: MediaViewerItem) -> NSMenuItem?
    /// Whether this process may play through the Mac's speakers at all: only the shipping app (`SystemDeviceGate`); a test
    /// process or a suite bundle never does, so its videos stay paused.
    var speakersAllowed: Bool { get }
    /// The live autoplay choice and clock shared with the viewer's window.
    var animationOptions: DisplayOptionsSource { get }
    /// Measures a manual animation run.
    var animationTime: TimeSource { get }
    /// Whether Reduce Motion is on for the viewer's fades and zoom.
    var reducesMotion: Bool { get }
    /// Whether Reduce Transparency is on, so the glass controls take their opaque form (C71, DESIGN.md 2.9.9).
    var reducesTransparency: Bool { get }
    /// Whether Increase Contrast is on, which the controls' symbols and the opaque shapes' edge follow (DESIGN.md 2.6);
    /// offscreen no appearance reports it, so it is given as the field's `DisplayOptions` give it.
    var increasesContrast: Bool { get }
    /// The viewer shows `item` now, or nothing once it closed: the window keeps the picture of the row that draws it while
    /// it shows it (`TimelineMediaInterest.keep(_:)`), and lets it go after.
    func showing(_ item: MediaViewerItem?)
    /// A viewer-size picture of `item`, for a picture no row or tile draws, asked at the person's priority and handed to
    /// `deliver` once decoded; nil when there is none to ask for. The viewer cancels it when it moves on.
    func viewerPicture(of item: MediaViewerItem, deliver: @escaping @MainActor (CGImage) -> Void) -> ModelTask?
    /// The conversation the pictures were shared in, which the header names; nil names none (a direct message).
    var place: MediaViewerPlace? { get }
}

extension MediaViewerSource {
    /// No conversation named.
    package var place: MediaViewerPlace? {
        nil
    }

    /// The system's player of the file, with the file's own sound.
    package func player(for url: URL) -> any MediaViewerPlayer {
        SystemVideoPlayer(url: url)
    }

    /// No Share.
    package func shareItem(for item: MediaViewerItem) -> NSMenuItem? {
        nil
    }

    /// The process's standing: the shipping app only.
    package var speakersAllowed: Bool {
        SystemDeviceGate.standing(of: .main) == .allowed
    }

    /// Uses the system's autoplay default where the caller has no local setting.
    package var animationOptions: DisplayOptionsSource { .shared }

    /// Uses the system clock where the caller has no injected one.
    package var animationTime: TimeSource { .system }

    /// The system's Reduce Motion setting now.
    package var reducesMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// The system's Reduce Transparency setting now.
    package var reducesTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    /// No row to keep.
    package func showing(_ item: MediaViewerItem?) {}

    /// No viewer-size picture.
    package func viewerPicture(of item: MediaViewerItem, deliver: @escaping @MainActor (CGImage) -> Void) -> ModelTask? {
        nil
    }

    /// The system's Increase Contrast setting now.
    package var increasesContrast: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }
}

/// What the viewer asks the window to do with a picture.
nonisolated package enum MediaViewerAction: Sendable, Equatable {
    /// Save… through the save panel.
    case save
    /// Copy the picture.
    case copy
    /// Share through the system's share menu.
    case share
    /// Close the viewer and show the message in its conversation.
    case showInConversation
    /// Open the original in Preview (an image) or QuickTime Player (a video).
    case openInApp
}

/// The media viewer of one window (DESIGN.md C71): Fabric's own view over the window's content, never a separate window
/// or a sheet. It opens at once with the picture the row already draws and asks for the original, showing its progress;
/// it pages through the conversation's pictures, zooms, plays a video in place, and closes with Escape, ⌘W, Close or a
/// click on the backdrop, giving the keyboard back to the view that had it.
///
/// While it shows, the field lists only the viewer to assistive applications (`FieldView.accessibilityChildren()`), and
/// no key reaches the window behind it except the menus' key equivalents it does not take itself.
@MainActor
package final class MediaViewer {
    /// The viewer showing in each window.
    private static var shown: [ObjectIdentifier: MediaViewer] = [:]

    package let view: MediaViewerView
    /// The pictures and the shown one.
    package private(set) var sequence: MediaViewerSequence
    /// What the window gives.
    private weak var source: (any MediaViewerSource)?
    private weak var window: NSWindow?
    /// The viewer follows the account window's effective autoplay setting.
    private var animationRegistration: DisplayOptionsRegistration?
    /// A manual animation ends after one decoded cycle on this clock.
    private let animationClock: OpenedClock
    /// The duration of the original's animation, when AppKit can display it.
    private var animationDuration: Duration?
    /// The pending completion of a manual run.
    private var manualPlayback: ModelTask?
    /// The responder that had the keyboard before, given back on close.
    private weak var previousResponder: NSResponder?
    /// The commands provided by this viewer.
    private let shortcuts = ShortcutDispatcher()
    /// The keyboard monitor.
    private var monitor: Any?
    /// The viewer's tasks: the fetch of each original.
    private let tasks = ModelTasks()
    /// The fetch of the shown picture's original.
    private var loading: ModelTask?
    private var progressDelay: ModelTask?
    /// Hears each original that arrived or failed, and each late one let go (tests wait on it).
    package var onArrival: @MainActor () -> Void = {}
    /// Counts loads, so a late answer for a picture no longer shown is dropped.
    private var generation = 0
    /// Comparing two pictures should not discard the detail the reader zoomed in on.
    /// Keep at most one previous still in this viewer, never its file or a player.
    private struct PreviousPicture {
        let item: MediaViewerItem
        let position: MediaViewerPictureView.Position
        let pixels: CGImage?
    }
    private var previousPicture: PreviousPicture?
    /// The file the shown picture plays from (a video), released when it changes or the viewer closes.
    private var openFile: OpenedFile?
    /// The view of a shown video, with the system's controls.
    private(set) var playerView: AVPlayerView?
    /// The player of the current video, including while readiness is pending.
    private var video: (any MediaViewerPlayer)?
    /// Whether this load is still waiting on the player's readiness.
    private var awaitsVideo = false
    /// Whether a video plays now (nil without a video).
    package var videoPlays: Bool? {
        playerView == nil ? nil : video?.isPlaying
    }
    /// Whether a shown video's sound is on (nil without a video): not muted, at the file's own volume.
    package var videoSoundOn: Bool? {
        playerView == nil ? nil : video?.soundOn
    }
    /// Whether the viewer still shows.
    package private(set) var isShown = false
    /// The viewer-size picture asked for the shown item while no row draws it.
    private var lateView: ModelTask?
    /// What fades the viewer's views (`LayerFading`; tests record).
    private var fader: any MediaViewerFading = LayerFading()
    /// Hears the close, once.
    private var onClose: () -> Void
    /// The account's avatar source and the conversation whose media is shown.
    private weak var avatars: (any RoomAvatarImages)?
    /// The conversation whose member records name the senders' photos.
    private let room: RoomId?

    private init(
        sequence: MediaViewerSequence, window: NSWindow, source: any MediaViewerSource, avatars: (any RoomAvatarImages)?, room: RoomId?,
        onClose: @escaping () -> Void
    ) {
        view = MediaViewerView()
        self.sequence = sequence
        self.source = source
        self.window = window
        self.avatars = avatars
        self.room = room
        self.onClose = onClose
        animationClock = .continuous(of: source.animationTime)
        animationRegistration = source.animationOptions.observe { [weak self] options in
            self?.animationOptionsChanged(autoplay: options.autoplay == .on)
        }
        view.onAnimationToggle = { [weak self] in self?.toggleManualAnimation() }
    }

    /// The key of the viewer's fades on a layer.
    package static let fadeKey = LayerFading.key

    /// Fades what `target` draws next (C71): the viewer coming in or going, a page crossfading, no zoom from the
    /// thumbnail. Nothing when `reducesMotion` (the lead, 2026-11-17: no fade under Reduce Motion).
    private func fade(_ target: NSView, unless reducesMotion: Bool) {
        guard !reducesMotion else {
            return
        }
        fader.fade(target)
    }

    /// The viewer showing in `window`, if one shows.
    package static func showing(in window: NSWindow?) -> MediaViewer? {
        window.flatMap { shown[ObjectIdentifier($0)] }
    }

    /// Shows `sequence` over `window`'s content, its shown picture first; `onClose` hears the close. Nil without a
    /// content view. A viewer already showing in the window closes first. VoiceOver's announcements go to `poster` while
    /// `screenReader` runs (tests record them).
    @discardableResult
    package static func show(
        _ sequence: MediaViewerSequence, in window: NSWindow, source: any MediaViewerSource,
        avatars: (any RoomAvatarImages)? = nil, room: RoomId? = nil,
        poster: any AccessibilityPosting = SystemAccessibilityPoster(), screenReader: any ScreenReaderStatus = SystemScreenReaderStatus(),
        fader: any MediaViewerFading = LayerFading(),
        onClose: @escaping () -> Void = {}
    ) -> MediaViewer? {
        guard let content = window.contentView else {
            return nil
        }
        showing(in: window)?.close()
        let viewer = MediaViewer(sequence: sequence, window: window, source: source, avatars: avatars, room: room, onClose: onClose)
        viewer.previousResponder = Self.owner(of: window.firstResponder)
        viewer.fader = fader
        viewer.view.fadeOriginal = fader.fade
        viewer.view.announce = { text, anchor in
            guard screenReader.state == .running else { return }
            poster.announce(text, priority: .medium, from: anchor)
        }
        viewer.view.install(in: content)
        viewer.isShown = true
        shown[ObjectIdentifier(window)] = viewer
        viewer.view.onCommand = { [weak viewer] command in viewer?.perform(command) }
        viewer.installShortcuts(in: viewer.shortcuts)
        if let shell = window as? ShellWindow {
            viewer.installShortcuts(in: shell.shortcuts)
        }
        viewer.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak viewer] event in
            guard let viewer, event.windowNumber == window.windowNumber else {
                return event
            }
            return viewer.key(event) ? nil : event
        }
        content.layoutSubtreeIfNeeded()
        viewer.retitleClose()
        viewer.showCurrent()
        if !source.reducesMotion {
            fader.reveal(viewer.view)
        }
        window.makeFirstResponder(viewer.view)
        window.recalculateKeyViewLoop()
        AccessibilityNotificationIsland.post(.created, for: viewer.view)
        poster.moveScreenReader(to: viewer.view.picture.imageView)
        viewer.view.announcePlace(paging: false)
        return viewer
    }

    /// The responder to give the keyboard back to for `responder`: a text field's, not the field editor it edits
    /// through.
    private static func owner(of responder: NSResponder?) -> NSResponder? {
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSResponder {
            return field
        }
        return responder
    }

    // MARK: Commands

    /// Carries out a control's command.
    package func perform(_ command: MediaViewerCommand) {
        switch command {
        case .close: close()
        case .previous: page { $0.previous() }
        case .next: page { $0.next() }
        case .zoomIn: view.picture.zoomIn()
        case .zoomOut: view.picture.zoomOut()
        case .actualSize: view.picture.actualSize()
        case .rotate: view.picture.rotateClockwise()
        case .zoomToFit:
            if view.picture.zoom?.isFitted ?? true {
                view.picture.actualSize()
            } else {
                view.picture.zoomToFit()
            }
        case .tryAgain: load()
        case .save: act(.save, from: view.saveButton)
        case .copy: act(.copy, from: view.copyButton)
        case .share: showShareMenu()
        case .more: showMoreMenu()
        }
    }

    /// Asks the window to act on the shown picture.
    private func act(_ action: MediaViewerAction, from control: NSView) {
        source?.perform(action, on: sequence.current, from: control)
        if action == .showInConversation {
            close()
        }
    }

    /// Moves to another picture.
    private func page(_ move: (inout MediaViewerSequence) -> Bool) {
        var moved = sequence
        guard move(&moved) else {
            return
        }
        let returning = previousPicture?.item == moved.current ? previousPicture : nil
        previousPicture = nil
        if sequence.current.kind == .image, view.showsOriginal, animationDuration == nil,
            let position = view.picture.positionInPicture, let pixels = view.picture.pixels {
            // Larger originals reuse the viewing position but follow the normal decode path.
            let fits = pixels.bytesPerRow <= (16 * 1024 * 1024) / max(1, pixels.height)
            previousPicture = PreviousPicture(item: sequence.current, position: position, pixels: fits ? pixels : nil)
        }
        sequence = moved
        fade(view, unless: source?.reducesMotion ?? false)
        showCurrent(returning)
        AccessibilityNotificationIsland.post(.layoutChanged, for: view)
        view.announcePlace(paging: true)
    }

    /// The conversation's pictures read again (`MediaViewerSequence.replacing`): the shown picture stays shown at its new
    /// place, or, when it is gone, its nearest neighbour shows; the viewer closes when nothing is left.
    package func replaceItems(_ items: [MediaViewerItem]) {
        guard isShown else {
            return
        }
        guard let replaced = sequence.replacing(items) else {
            close()
            return
        }
        let shownBefore = sequence.current.id
        sequence = replaced
        if let previousPicture, !replaced.items.contains(previousPicture.item) { self.previousPicture = nil }
        if replaced.current.id == shownBefore {
            view.updatePlace(position: replaced.index + 1, count: replaced.items.count, hasPrevious: replaced.hasPrevious, hasNext: replaced.hasNext)
        } else {
            showCurrent()
        }
    }

    /// The picture whose message was removed leaves; the viewer shows the next one, or closes when none is left.
    package func remove(_ event: EventId) {
        guard sequence.items.contains(where: { $0.id == event }) else {
            return
        }
        let wasShown = sequence.current.id == event
        if previousPicture?.item.id == event { previousPicture = nil }
        guard let left = sequence.removing(event) else {
            close()
            return
        }
        sequence = left
        if wasShown {
            showCurrent()
        } else {
            view.updatePlace(position: left.index + 1, count: left.items.count, hasPrevious: left.hasPrevious, hasNext: left.hasNext)
        }
    }

    /// Routes viewer commands in the app and in a test window.
    private func installShortcuts(in dispatcher: ShortcutDispatcher) {
        let inViewer = { [weak self] in self?.isShown == true }
        for (command, control) in SearchCallFileShortcuts.viewerControls {
            dispatcher.register(command, isInScope: inViewer, isEnabled: { [weak self] in self?.canPerform(control) == true },
                                perform: { [weak self] in self?.perform(control) })
        }
        for (command, change) in SearchCallFileShortcuts.viewerArrows {
            dispatcher.register(command, isInScope: inViewer, isEnabled: { [weak self] in self?.canMove(change) == true },
                                perform: { [weak self] in self?.move(change) })
        }
        dispatcher.register(SearchCallFileShortcuts.videoPlayPause, isInScope: inViewer, isEnabled: { [weak self] in self?.video != nil },
                            perform: { [weak self] in self?.togglePlayback() })
        dispatcher.register(SearchCallFileShortcuts.showMediaInConversation, isInScope: inViewer,
                            isEnabled: { [weak self] in self?.source?.offers(.showInConversation) == true },
                            perform: { [weak self] in self?.chooseCurrentFromMore(.showInConversation) })
        dispatcher.register(SearchCallFileShortcuts.openMediaInApp, isInScope: inViewer,
                            isEnabled: { [weak self] in self?.view.phase == .shown && self?.source?.offers(.openInApp) == true },
                            perform: { [weak self] in self?.chooseCurrentFromMore(.openInApp) })
    }

    /// Availability shared with the viewer's buttons and menu.
    private func canPerform(_ control: MediaViewerCommand) -> Bool {
        switch control {
        case .close, .more: true
        case .previous: sequence.hasPrevious
        case .next: sequence.hasNext
        case .zoomIn: canZoomIn
        case .zoomOut: canZoomOut
        case .actualSize: canShowActualSize
        case .zoomToFit: zoomsAnImage
        case .rotate: zoomsAnImage && view.showsPicture
        case .tryAgain: !view.retryButton.isHidden
        case .save: view.phase == .shown && source?.offers(.save) == true
        case .copy: view.phase == .shown && sequence.current.kind == .image && source?.offers(.copy) == true
        case .share: !view.shareButton.isHidden
        }
    }

    /// Horizontal movement pages when the picture fits, and otherwise pans.
    private func canMove(_ change: CGVector) -> Bool {
        if window?.firstResponder is NSSlider, view.transport != nil { return false }
        if view.picture.zoom?.overfills == true {
            return true
        }
        return change.dx < 0 ? sequence.hasPrevious : change.dx > 0 && sequence.hasNext
    }

    /// Moves within the picture or to its neighbouring file.
    private func move(_ change: CGVector) {
        if view.picture.zoom?.overfills == true {
            view.picture.pan(by: change)
        } else if change.dx < 0 {
            perform(.previous)
        } else if change.dx > 0 {
            perform(.next)
        }
    }

    /// Takes the viewer's current keys before the content beneath it can act on them.
    package func key(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let editing = ShortcutBindings.shared
        let region: FocusDirection? = if editing.keys(for: NavigationShortcuts.nextSection).contains(where: { $0.matches(event) }) {
            .forward
        } else if editing.keys(for: NavigationShortcuts.previousSection).contains(where: { $0.matches(event) }) {
            .backward
        } else {
            nil
        }
        if let direction = ShellWindow.tabDirection(of: event) ?? region {
            moveFocus(direction)
            return true
        }
        if focusedButtonTakesSpace(event) { return false }
        if let slider = window?.firstResponder as? NSSlider, let bar = view.transport, slider.isDescendant(of: bar),
           MenuModifiers(event.modifierFlags).isEmpty, [123, 124, 125, 126].contains(event.keyCode) {
            slider.keyDown(with: event)
            return true
        }
        if shortcuts.handle(event, textHasFocus: false, hasMarkedText: false, windowUnderSheet: false) == .handled {
            return true
        }
        let windowCommands: [(ShortcutCommand, MediaViewerCommand)] = [
            (WindowShortcuts.closeWindow, .close), (WindowShortcuts.bigger, .zoomIn),
            (WindowShortcuts.smaller, .zoomOut), (WindowShortcuts.actualSize, .actualSize),
        ]
        for (command, control) in windowCommands where editing.keys(for: command).contains(where: { $0.matches(event) }) {
            if canPerform(control) {
                perform(control)
            }
            return true
        }
        if !MenuModifiers(event.modifierFlags).isEmpty { return false }
        let characters = event.charactersIgnoringModifiers
        return characters != "\t" && characters != "\u{19}"
    }

    /// Leaves an unmodified Space to the viewer button holding native keyboard focus.
    func focusedButtonTakesSpace(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, MenuModifiers(event.modifierFlags).isEmpty,
              event.charactersIgnoringModifiers == " ", let button = window?.firstResponder as? NSButton else { return false }
        return button.isDescendant(of: view)
    }

    /// Keeps Tab and Shift-Tab within the visible and enabled viewer controls.
    private func moveFocus(_ direction: FocusDirection) {
        guard let window else { return }
        let buttons = (view.keyButtons + (view.transport?.controls ?? [])).filter(\.canBecomeKeyView)
        guard !buttons.isEmpty else { return }
        let ordered = direction == .forward ? buttons : Array(buttons.reversed())
        let index = ordered.firstIndex { $0 === window.firstResponder }
        let next = index.flatMap { ordered.dropFirst($0 + 1).first } ?? ordered.first
        if let next { window.makeFirstResponder(next) }
    }

    // MARK: Showing a picture

    /// Shows the current picture: its preview at once, then its original.
    private func showCurrent(_ returning: PreviousPicture? = nil) {
        finishManualAnimation()
        animationDuration = nil
        releasePlayer()
        let item = sequence.current
        lateView?.cancel()
        lateView = nil
        source?.showing(item)
        view.reducesTransparency = source?.reducesTransparency == true
        view.reducesMotion = source?.reducesMotion == true
        view.picture.zoomDuration = view.reducesMotion ? 0 : MotionToken.quick.seconds
        view.increasesContrast = source?.increasesContrast == true
        var actions: Set<MediaViewerCommand> = []
        if source?.offers(.save) == true { actions.insert(.save) }
        if source?.offers(.copy) == true { actions.insert(.copy) }
        if source?.shareItem(for: item) != nil { actions.insert(.share) }
        view.show(
            item, preview: returning?.pixels ?? source?.preview(of: item), position: sequence.index + 1, count: sequence.items.count, hasPrevious: sequence.hasPrevious,
            hasNext: sequence.hasNext, avatars: avatars, room: room, actions: actions, place: source?.place)
        if let returning {
            if let pixels = returning.pixels {
                cancelLoad()
                view.showDecodedOriginal(pixels, animated: nil, reducesMotion: true, autoplay: false)
                view.picture.restore(returning.position)
                onArrival()
                return
            }
            view.picture.restore(returning.position)
        }
        if !view.showsPicture {
            // No row or tile draws it (a picture the viewer paged to): a viewer-size picture is asked for while the
            // original comes, and shown unless the original came first.
            lateView = source?.viewerPicture(of: item) { [weak self] image in
                guard let self, self.isShown, self.sequence.current.id == item.id else {
                    return
                }
                self.view.showLatePreview(image)
            }
        }
        load()
    }

    private func cancelLoad() {
        dismissTrackedMenu()
        progressDelay?.cancel()
        progressDelay = nil
        loading?.cancel()
        loading = nil
        generation += 1
    }

    /// Asks for the original of the shown picture and shows it when it arrives; a late answer for a picture no longer
    /// shown, or after the viewer closed, is released.
    private func load() {
        cancelLoad()
        let current = generation
        let item = sequence.current
        view.defersPreviewProgress = item.kind == .image
        view.update(.loading(.waiting))
        guard let source else {
            return
        }
        if view.defersPreviewProgress {
            let clock = animationClock
            let deadline = clock.now.advanced(by: MotionToken.loadingDelay.duration)
            progressDelay = tasks.spawnCancellable(tracked: source.animationTime.activity, "viewer.progress") { [weak self] in
                do { try await clock.sleep(until: deadline) } catch { return }
                guard !Task.isCancelled, let self, self.generation == current else { return }
                self.view.defersPreviewProgress = false
            }
        }
        loading = tasks.spawnCancellable { [weak self] in
            let result = await source.original(of: item) { [weak self] progress in
                self?.progressed(progress, generation: current)
            }
            self?.answered(result, for: item, generation: current)
        }
    }

    /// The original of load `generation` came `progress` far: shown while that load is the shown picture's.
    private func progressed(_ progress: MediaViewerProgress, generation load: Int) {
        guard generation == load, isShown else {
            return
        }
        view.update(.loading(progress))
    }

    /// Load `generation` ended: shown while it is the shown picture's; a late original is released.
    private func answered(_ result: Result<OpenedFile, MediaOpenFailure>, for item: MediaViewerItem, generation load: Int) {
        guard generation == load, isShown else {
            if case .success(let file) = result {
                file.close()
            }
            onArrival()
            return
        }
        arrived(result, for: item, generation: load)
    }

    /// The original arrived, or did not; `onArrival` runs once it is shown, said or let go (a picture once decoded).
    private func arrived(_ result: Result<OpenedFile, MediaOpenFailure>, for item: MediaViewerItem, generation load: Int) {
        var preparingOriginal = false
        defer {
            if !preparingOriginal {
                onArrival()
            }
        }
        switch result {
        case .failure(let failure):
            progressDelay?.cancel()
            view.update(.failed(reason: failure.explanation, canRetry: failure.mayHelpToRetry))
        case .success(let file):
            switch item.kind {
            case .image:
                // Decoded off the main thread within the received-media bounds (`ImageDecoder.decodeOriginal`: at most
                // 50 MP, a larger picture scaled down to it, one past the decode cap or stating no size not decoded),
                // then the file is let go: a decrypted copy lives only as long as it is read.
                let input = file.plaintext.imageInput
                loading = tasks.spawnCancellable { [weak self] in
                    let decoded = await Result { () async throws(MediaFailure) in try await ImageDecoder.decodeOriginal(input) }
                    let duration = if case .success = decoded { await AnimatedImage.cycleDuration(of: input) } else { nil as Duration? }
                    let moving = duration == nil ? nil : Self.animatedOriginal(input)
                    file.close()
                    self?.decodedOriginal(decoded, animated: moving, duration: duration, generation: load)
                }
                preparingOriginal = true
            case .video:
                guard let url = file.url else {
                    file.close()
                    view.update(.failed(reason: MediaOpenFailure.notAFile.explanation, canRetry: false))
                    return
                }
                guard let source else {
                    file.close()
                    return
                }
                openFile = file
                preparingOriginal = true
                prepareVideo(source.player(for: url), generation: load)
            }
        }
    }

    /// The picture of `input` as AppKit draws it with its frames, when it has more than one; nil for a still picture.
    private static func animatedOriginal(_ input: ImageInput) -> NSImage? {
        let data: Data?
        switch input {
        case .data(let bytes): data = bytes
        case .file(let url): data = try? Data(contentsOf: url)
        }
        guard let data, let image = NSImage(data: data), MediaViewerView.isAnimated(image) else {
            return nil
        }
        return image
    }

    /// The original of load `generation` was decoded, or refused: shown, or said, while that load is the shown picture's.
    private func decodedOriginal(_ result: Result<CGImage, MediaFailure>, animated: NSImage?, duration: Duration?, generation load: Int) {
        defer { onArrival() }
        guard generation == load, isShown else {
            return
        }
        progressDelay?.cancel()
        switch result {
        case .success(let picture):
            animationDuration = animated == nil ? nil : duration
            view.showDecodedOriginal(
                picture, animated: animated, reducesMotion: source?.reducesMotion ?? false,
                autoplay: source?.animationOptions.options.autoplay == .on)
        case .failure(.tooManyPixels):
            view.update(.failed(reason: MediaStrings.viewerTooLarge, canRetry: false), saveWithoutPreview: true)
        case .failure:
            view.update(.failed(reason: MediaOpenFailure.notAFile.explanation, canRetry: false))
        }
    }

    /// Runs one cycle or stops it using the same native picture button.
    private func toggleManualAnimation() {
        if manualPlayback != nil {
            finishManualAnimation()
            return
        }
        guard let duration = animationDuration, view.beginManualAnimation() else { return }
        let clock = animationClock
        let deadline = clock.now.advanced(by: duration)
        manualPlayback = tasks.spawnCancellable { [weak self] in
            do { try await clock.sleep(until: deadline) } catch { return }
            guard !Task.isCancelled else { return }
            self?.finishManualAnimation()
        }
    }

    /// Returns the button to Play and drops the old completion, including when leaving the picture.
    private func finishManualAnimation() {
        guard let playback = manualPlayback else { return }
        manualPlayback = nil
        playback.cancel()
        view.finishManualAnimation()
    }

    /// Waits until the viewer's pending fetch or animation tasks have finished.
    package func settled() async {
        await tasks.settled()
    }

    /// Only an autoplay change interrupts an active manual run.
    private func animationOptionsChanged(autoplay: Bool) {
        if autoplay { finishManualAnimation() }
        view.applyAnimationAutoplay(autoplay)
    }

    /// Keeps the preview and loading indicator until the player can open the original.
    private func prepareVideo(_ player: any MediaViewerPlayer, generation load: Int) {
        video = player
        awaitsVideo = true
        view.update(.loading(.finishing))
        player.watchReadiness { [weak self] ready in
            self?.videoReadinessChanged(ready, generation: load)
        }
    }

    /// Shows the ready player or reports an unreadable video for the current load.
    private func videoReadinessChanged(_ ready: Bool, generation load: Int) {
        guard generation == load, isShown, awaitsVideo, let player = video else { return }
        awaitsVideo = false
        player.stopWatchingReadiness()
        defer { onArrival() }
        guard ready else {
            releasePlayer()
            view.update(.failed(reason: MediaOpenFailure.notAFile.explanation, canRetry: false))
            return
        }
        let shown = AVPlayerView(frame: .zero)
        shown.identifier = NSUserInterfaceItemIdentifier("fabric.design.media-viewer-player")
        shown.controlsStyle = .none
        shown.player = player.avPlayer
        view.showPlayer(shown)
        view.showTransport(player.avPlayer.map(VideoPlaybackBar.init))
        playerView = shown
        view.update(.shown)
        if let source, source.speakersAllowed, MediaViewerPlayback.start(callConnected: source.callConnected) == .plays {
            player.play()
        }
    }

    /// Space on a video.
    private func togglePlayback() {
        guard playerView != nil, let video else {
            return
        }
        if video.isPlaying {
            video.pause()
        } else {
            video.play()
        }
    }

    /// Stops the video, if one plays, and lets its player and file go.
    private func releasePlayer() {
        awaitsVideo = false
        video?.stopWatchingReadiness()
        video?.pause()
        video = nil
        playerView?.player = nil
        view.showTransport(nil)
        view.showPlayer(nil)
        playerView = nil
        openFile?.close()
        openFile = nil
    }

    // MARK: Menus

    /// File › Close Window's item and the title it had before the viewer named it Close Viewer.
    private var closeItem: (item: NSMenuItem, title: String)?

    /// File › Close Window reads Close Viewer while the viewer shows (its delegate closes the viewer, not the window).
    private func retitleClose() {
        guard let item = Self.closeWindowItem(in: NSApp.mainMenu) else {
            return
        }
        closeItem = (item, item.title)
        item.title = MediaStrings.viewerCloseViewer
    }

    /// Puts File › Close Window's own title back.
    private func restoreCloseTitle() {
        if let closeItem, closeItem.item.title == MediaStrings.viewerCloseViewer {
            closeItem.item.title = closeItem.title
        }
        closeItem = nil
    }

    /// The menu bar's item that sends `performClose:`.
    private static func closeWindowItem(in menu: NSMenu?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.action == #selector(NSWindow.performClose(_:)) {
                return item
            }
            if let found = closeWindowItem(in: item.submenu) {
                return found
            }
        }
        return nil
    }

    /// Whether the View menu's zoom items apply: the shown picture is an image (a video has none).
    package var zoomsAnImage: Bool {
        sequence.current.kind == .image
    }

    /// Whether Zoom In can act now.
    package var canZoomIn: Bool {
        zoomsAnImage && (view.picture.zoom?.canZoomIn ?? false)
    }

    /// Whether Zoom Out can act now.
    package var canZoomOut: Bool {
        zoomsAnImage && (view.picture.zoom?.canZoomOut ?? false)
    }

    /// Whether Actual Size can act now: the picture is not at actual size.
    package var canShowActualSize: Bool {
        zoomsAnImage && view.picture.zoom.map { abs($0.scale - 1) > 0.001 } ?? false
    }

    // MARK: More

    /// The More menu: Show in Conversation, Open in Preview (or QuickTime Player), Save…, Copy, Share.
    package func moreMenu() -> NSMenu {
        let menu = NSMenu()
        let item = sequence.current
        let target = MoreTarget(viewer: self, event: item.id, generation: generation)
        moreTarget = target
        let loaded = view.phase == .shown
        let entries: [(String, MediaViewerAction, Bool)] = [
            (MediaStrings.viewerShowInConversation, .showInConversation, true),
            (item.kind == .video ? MediaStrings.viewerOpenInQuickTime : MediaStrings.viewerOpenInPreview, .openInApp, loaded),
            (MediaStrings.viewerSave, .save, view.saveButton.isEnabled),
            (MediaStrings.viewerCopy, .copy, loaded && item.kind == .image),
        ]
        for (index, entry) in entries.enumerated() where !(entry.1 == .copy && item.kind != .image) && (source?.offers(entry.1) ?? false) {
            if index == 2 {
                menu.addItem(.separator())
            }
            let menuItem = NSMenuItem(title: entry.0, action: #selector(MoreTarget.chosen(_:)), keyEquivalent: "")
            if let command = moreShortcut(for: entry.1) {
                ShortcutBindings.shared.showKey(for: command, in: menuItem)
            }
            menuItem.target = target
            menuItem.representedObject = MoreChoice(action: entry.1)
            menuItem.isEnabled = entry.2
            menu.addItem(menuItem)
        }
        if let share = source?.shareItem(for: item) {
            menu.addItem(share)
        }
        menu.autoenablesItems = false
        return menu
    }

    /// The registry command for a configurable action in the viewer's More menu.
    private func moreShortcut(for action: MediaViewerAction) -> ShortcutCommand? {
        switch action {
        case .showInConversation: return SearchCallFileShortcuts.showMediaInConversation
        case .openInApp: return SearchCallFileShortcuts.openMediaInApp
        case .save: return SearchCallFileShortcuts.viewerControls.first { $0.1 == .save }?.0
        case .copy: return SearchCallFileShortcuts.viewerControls.first { $0.1 == .copy }?.0
        case .share: return SearchCallFileShortcuts.viewerControls.first { $0.1 == .share }?.0
        }
    }

    /// The Share button: the system's sharing services over the shown picture, from the window's share path, which
    /// writes the file only when a service asks for it.
    private func showShareMenu() {
        guard let submenu = source?.shareItem(for: sequence.current)?.submenu else {
            return
        }
        track(submenu, below: view.shareButton)
    }

    /// The target of the More menu's items, made with the menu.
    private var moreTarget: MoreTarget?
    /// The native menu presented over the current picture.
    private weak var trackedMenu: NSMenu?

    /// Uses the More menu's guard for a shortcut on the picture currently shown.
    private func chooseCurrentFromMore(_ action: MediaViewerAction) {
        chooseFromMore(action, event: sequence.current.id, generation: generation)
    }

    /// A More choice is valid only for the load and reachable action it was offered for.
    fileprivate func chooseFromMore(_ action: MediaViewerAction, event: EventId, generation: Int) {
        guard isShown, self.generation == generation, sequence.current.id == event, source?.offers(action) == true else { return }
        switch action {
        case .showInConversation: break
        case .openInApp where view.phase == .shown: break
        case .save where view.saveButton.isEnabled: break
        case .copy where view.copyButton.isEnabled && sequence.current.kind == .image: break
        default: return
        }
        act(action, from: view.moreButton)
    }

    /// Pops the More menu up under its button.
    private func showMoreMenu() {
        track(moreMenu(), below: view.moreButton)
    }

    /// Keeps the native tracking loop cancellable when its picture or load goes away.
    private func track(_ menu: NSMenu, below button: NSView) {
        trackedMenu = menu
        defer { if trackedMenu === menu { trackedMenu = nil } }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + MediaViewerMetrics.menuGap), in: button)
    }

    /// Dismisses any More or Share menu that belongs to the preceding picture or load.
    private func dismissTrackedMenu() {
        let menu = trackedMenu
        trackedMenu = nil
        menu?.cancelTracking()
    }

    // MARK: Closing

    /// Takes the viewer down and returns focus, in one frame: the conversation under it is final in the first frame
    /// after the close (DECISIONS.md, Motion), with no fade of the window's content. A shell command can take over
    /// immediately.
    package func close() {
        guard isShown else {
            return
        }
        isShown = false
        previousPicture = nil
        animationRegistration?.cancel()
        animationRegistration = nil
        finishManualAnimation()
        cancelLoad()
        lateView?.cancel()
        lateView = nil
        source?.showing(nil)
        restoreCloseTitle()
        tasks.cancelAll()
        releasePlayer()
        view.uninstall()
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        if let window {
            if Self.shown[ObjectIdentifier(window)] === self {
                Self.shown[ObjectIdentifier(window)] = nil
            }
            window.recalculateKeyViewLoop()
            let gone = (previousResponder as? NSView).map { responder in window.contentView.map { !responder.isDescendant(of: $0) } ?? true } ?? false
            window.makeFirstResponder(gone ? nil : previousResponder)
            if !gone, let element = previousResponder as? NSView {
                AccessibilityNotificationIsland.post(.focusedUIElementChanged, for: element)
            }
        }
        let listener = onClose
        onClose = {}
        listener()
    }
}

/// The player of a video the viewer shows: the system's (`SystemVideoPlayer`), or a test's that records and plays nothing.
@MainActor
package protocol MediaViewerPlayer: AnyObject {
    /// The system player the player view shows, if there is one.
    var avPlayer: AVPlayer? { get }
    /// Whether it plays now.
    var isPlaying: Bool { get }
    /// Whether its sound is on: not muted, at the file's own volume.
    var soundOn: Bool { get }
    /// Reports when this item can play, or when opening it fails.
    func watchReadiness(_ answer: @escaping @MainActor @Sendable (Bool) -> Void)
    /// Stops watching an item that was replaced or closed.
    func stopWatchingReadiness()
    /// Starts playing.
    func play()
    func pause()
}

extension MediaViewerPlayer {
    /// A player with no native loading phase reports readiness immediately.
    package func watchReadiness(_ answer: @escaping @MainActor @Sendable (Bool) -> Void) { answer(true) }

    /// An immediately ready player has no observation to cancel.
    package func stopWatchingReadiness() {}
}

/// The system's player of a video file, with the file's own sound.
@MainActor
final class SystemVideoPlayer: MediaViewerPlayer {
    let player: AVPlayer
    /// The readiness observation for the current item, before it appears in the viewer.
    private var readiness: NSKeyValueObservation?

    /// A player of the file at `url`.
    init(url: URL) {
        player = AVPlayer(url: url)
    }

    var avPlayer: AVPlayer? {
        player
    }

    /// Whether its rate is not zero.
    var isPlaying: Bool {
        player.rate != 0
    }

    /// Whether it is not muted and its volume is up.
    var soundOn: Bool {
        !player.isMuted && player.volume > 0
    }

    /// Observes the item, including an already-ready or already-failed initial state.
    func watchReadiness(_ answer: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard let item = player.currentItem else {
            answer(false)
            return
        }
        readiness = item.observe(\.status, options: [.initial, .new]) { item, _ in
            let status = item.status
            guard status == .readyToPlay || status == .failed else { return }
            let ready = status == .readyToPlay
            DispatchQueue.main.async { answer(ready) }
        }
    }

    /// Discards readiness when the viewer moves on.
    func stopWatchingReadiness() {
        readiness?.invalidate()
        readiness = nil
    }

    func play() {
        player.play()
    }

    func pause() {
        player.pause()
    }
}

/// A More menu item's choice.
private final class MoreChoice: NSObject {
    let action: MediaViewerAction

    init(action: MediaViewerAction) {
        self.action = action
    }
}

/// The More menu's target.
@MainActor
private final class MoreTarget: NSObject {
    /// The viewer the menu acts for.
    private weak var viewer: MediaViewer?

    /// The item those actions were offered for.
    private let event: EventId
    /// The shown file request when the menu was made.
    private let generation: Int

    /// Binds the native target to one viewer item and generation.
    init(viewer: MediaViewer, event: EventId, generation: Int) {
        self.viewer = viewer
        self.event = event
        self.generation = generation
    }

    /// An enabled item was chosen.
    @objc func chosen(_ sender: NSMenuItem) {
        guard sender.isEnabled, let choice = sender.representedObject as? MoreChoice else {
            return
        }
        viewer?.chooseFromMore(choice.action, event: event, generation: generation)
    }
}

extension MediaOpenFailure {
    /// Whether asking again may help: a network failure, a file not ready yet, a full disk; not a damaged, undecryptable,
    /// missing or web file.
    package var mayHelpToRetry: Bool {
        switch self {
        case .unavailable(let failure):
            switch failure {
            case .network(.rejected(.notFound, status: _)): false
            case .network, .notYetUploaded, .awaitingUserAction, .storage: true
            case .tooLarge, .hashMismatch, .decryptionFailed, .unsupportedFormat, .tooManyPixels, .largerThanAllowed: false
            }
        case .interrupted: true
        case .noSource, .undecryptable, .notAFile, .unmarked, .webContent: false
        }
    }
}
