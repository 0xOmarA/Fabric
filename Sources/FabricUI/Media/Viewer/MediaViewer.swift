package import AppKit
package import AVKit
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
    /// The viewer's live autoplay choice.
    var animationOptions: DisplayOptionsSource { get }
    /// Whether Reduce Motion removes the viewer's transitions.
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
}

extension MediaViewerSource {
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

    /// The system's autoplay setting when the source supplies no local preference.
    package var animationOptions: DisplayOptionsSource {
        .shared
    }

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
///
/// ```swift
/// MediaViewer.show(sequence, in: window, source: self)
/// ```
@MainActor
package final class MediaViewer {
    /// The viewer showing in each window.
    private static var shown: [ObjectIdentifier: MediaViewer] = [:]

    /// The view.
    package let view: MediaViewerView
    /// The pictures and the shown one.
    package private(set) var sequence: MediaViewerSequence
    /// What the window gives.
    private weak var source: (any MediaViewerSource)?
    /// The viewer follows autoplay changes for as long as it is open.
    private var animationRegistration: DisplayOptionsRegistration?
    /// The window.
    private weak var window: NSWindow?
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
    /// Hears each original that arrived or failed, and each late one let go (tests wait on it).
    package var onArrival: @MainActor () -> Void = {}
    /// Counts loads, so a late answer for a picture no longer shown is dropped.
    private var generation = 0
    /// The file the shown picture plays from (a video), released when it changes or the viewer closes.
    private var openFile: OpenedFile?
    /// The view of a shown video, with the system's controls.
    private(set) var playerView: AVPlayerView?
    /// The player of a shown video.
    private var video: (any MediaViewerPlayer)?
    /// Whether a video plays now (nil without a video).
    package var videoPlays: Bool? {
        video?.isPlaying
    }
    /// Whether a shown video's sound is on (nil without a video): not muted, at the file's own volume.
    package var videoSoundOn: Bool? {
        video?.soundOn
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

    /// A viewer of `sequence` in `window`.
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
        animationRegistration = source.animationOptions.observe { [weak self] options in
            self?.view.applyAutoplay(options.autoplay)
        }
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
        viewer.view.fader = fader
        viewer.view.poster = poster
        viewer.view.screenReader = screenReader
        viewer.view.frame = content.bounds
        viewer.view.autoresizingMask = [.width, .height]
        viewer.fade(content, unless: source.reducesMotion)
        content.addSubview(viewer.view, positioned: .above, relativeTo: nil)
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
        window.makeFirstResponder(viewer.view)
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
        sequence = moved
        fade(view, unless: source?.reducesMotion ?? false)
        showCurrent()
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
        guard let left = sequence.removing(event) else {
            close()
            return
        }
        sequence = left
        if wasShown {
            showCurrent()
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
                            perform: { [weak self] in self?.chooseFromMore(.showInConversation) })
        dispatcher.register(SearchCallFileShortcuts.openMediaInApp, isInScope: inViewer,
                            isEnabled: { [weak self] in self?.view.phase == .shown && self?.source?.offers(.openInApp) == true },
                            perform: { [weak self] in self?.chooseFromMore(.openInApp) })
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
        case .tryAgain: !view.retryButton.isHidden
        case .save: view.phase == .shown && source?.offers(.save) == true
        case .copy: view.phase == .shown && sequence.current.kind == .image && source?.offers(.copy) == true
        case .share: !view.shareButton.isHidden
        }
    }

    /// Horizontal movement pages when the picture fits, and otherwise pans.
    private func canMove(_ change: CGVector) -> Bool {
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
        if shortcuts.handle(event, textHasFocus: false, hasMarkedText: false, windowUnderSheet: false) == .handled {
            return true
        }
        let editing = ShortcutBindings.shared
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

    /// Shows the current picture: its preview at once, then its original.
    private func showCurrent() {
        releasePlayer()
        let item = sequence.current
        lateView?.cancel()
        lateView = nil
        source?.showing(item)
        view.transparency = source?.reducesTransparency == true ? .reduced : .standard
        view.contrast = source?.increasesContrast == true ? .increased : .standard
        view.shareButton.isHidden = source?.shareItem(for: item) == nil
        view.show(
            item, preview: source?.preview(of: item), position: sequence.index + 1, count: sequence.items.count, hasPrevious: sequence.hasPrevious,
            hasNext: sequence.hasNext, avatars: avatars, room: room)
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

    /// Asks for the original of the shown picture and shows it when it arrives; a late answer for a picture no longer
    /// shown, or after the viewer closed, is released.
    private func load() {
        loading?.cancel()
        generation += 1
        let current = generation
        let item = sequence.current
        view.update(.loading(.waiting))
        guard let source else {
            return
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
        var decoding = false
        defer {
            if !decoding {
                onArrival()
            }
        }
        switch result {
        case .failure(let failure):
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
                    // A picture of several frames that decoded within the bounds is shown from its own bytes, so it
                    // uses the same autoplay choice as the conversation.
                    let moving = (try? decoded.get()) != nil ? Self.animatedOriginal(input) : nil
                    file.close()
                    self?.decodedOriginal(decoded, animated: moving, generation: load)
                }
                decoding = true
            case .video:
                guard let url = file.url else {
                    file.close()
                    view.update(.failed(reason: MediaOpenFailure.notAFile.explanation, canRetry: false))
                    return
                }
                openFile = file
                play(url)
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
    private func decodedOriginal(_ result: Result<CGImage, MediaFailure>, animated: NSImage?, generation load: Int) {
        defer { onArrival() }
        guard generation == load, isShown else {
            return
        }
        switch result {
        case .success(let picture):
            view.showOriginal(
                animated ?? NSImage(cgImage: picture, size: .zero),
                reducesMotion: source?.reducesMotion ?? false, autoplay: source?.animationOptions.options.autoplay ?? .on)
        case .failure(.tooManyPixels):
            view.update(.failed(reason: MediaStrings.viewerTooLarge, canRetry: false))
        case .failure:
            view.update(.failed(reason: MediaOpenFailure.notAFile.explanation, canRetry: false))
        }
    }

    /// Plays the video at `url` in place, with its sound, unless a call is connected.
    private func play(_ url: URL) {
        guard let source else {
            return
        }
        let shown = AVPlayerView(frame: view.shownPictureFrame())
        shown.controlsStyle = .floating
        let player = source.player(for: url)
        shown.player = player.avPlayer
        view.addSubview(shown, positioned: .above, relativeTo: view.picture)
        playerView = shown
        video = player
        view.update(.shown)
        if source.speakersAllowed, MediaViewerPlayback.start(callConnected: source.callConnected) == .plays {
            player.play()
        }
    }

    /// Space on a video.
    private func togglePlayback() {
        guard let video else {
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
        video?.pause()
        video = nil
        playerView?.player = nil
        playerView?.removeFromSuperview()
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
        let target = MoreTarget(viewer: self)
        moreTarget = target
        let item = sequence.current
        let loaded = view.phase == .shown
        let entries: [(String, MediaViewerAction, Bool)] = [
            (MediaStrings.viewerShowInConversation, .showInConversation, true),
            (item.kind == .video ? MediaStrings.viewerOpenInQuickTime : MediaStrings.viewerOpenInPreview, .openInApp, loaded),
            (MediaStrings.viewerSave, .save, loaded),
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
        let button = view.shareButton
        submenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    /// The target of the More menu's items, made with the menu.
    private var moreTarget: MoreTarget?

    /// A choice of the More menu.
    fileprivate func chooseFromMore(_ action: MediaViewerAction) {
        act(action, from: view.moreButton)
    }

    /// Pops the More menu up under its button.
    private func showMoreMenu() {
        let button = view.moreButton
        moreMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    // MARK: Closing

    /// Takes the viewer down, lets the original go and gives the keyboard back to the view that had it.
    package func close() {
        animationRegistration?.cancel()
        animationRegistration = nil

        guard isShown else {
            return
        }
        isShown = false
        lateView?.cancel()
        lateView = nil
        source?.showing(nil)
        restoreCloseTitle()
        loading?.cancel()
        loading = nil
        tasks.cancelAll()
        releasePlayer()
        if let content = window?.contentView {
            fade(content, unless: source?.reducesMotion ?? false)
        }
        view.removeFromSuperview()
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        if let window {
            if Self.shown[ObjectIdentifier(window)] === self {
                Self.shown[ObjectIdentifier(window)] = nil
            }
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
    /// Starts playing.
    func play()
    /// Pauses.
    func pause()
}

/// The system's player of a video file, with the file's own sound.
@MainActor
final class SystemVideoPlayer: MediaViewerPlayer {
    /// The player.
    let player: AVPlayer

    /// A player of the file at `url`.
    init(url: URL) {
        player = AVPlayer(url: url)
    }

    /// The player.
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

    /// Plays.
    func play() {
        player.play()
    }

    /// Pauses.
    func pause() {
        player.pause()
    }
}

/// A More menu item's choice.
private final class MoreChoice: NSObject {
    /// The action.
    let action: MediaViewerAction

    /// A choice of `action`.
    init(action: MediaViewerAction) {
        self.action = action
    }
}

/// The More menu's target.
@MainActor
private final class MoreTarget: NSObject {
    /// The viewer the menu acts for.
    private weak var viewer: MediaViewer?

    /// A target that hands every choice to `viewer`.
    init(viewer: MediaViewer) {
        self.viewer = viewer
    }

    /// An item was chosen.
    @objc func chosen(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? MoreChoice else {
            return
        }
        viewer?.chooseFromMore(choice.action)
    }
}

extension MediaOpenFailure {
    /// Whether asking again may help: a network failure, a file not ready yet, a full disk; not a damaged, undecryptable,
    /// missing or web file.
    package var mayHelpToRetry: Bool {
        switch self {
        case .unavailable(let failure):
            switch failure {
            case .network, .notYetUploaded, .awaitingUserAction, .storage: true
            case .tooLarge, .hashMismatch, .decryptionFailed, .unsupportedFormat, .tooManyPixels, .largerThanAllowed: false
            }
        case .interrupted: true
        case .noSource, .undecryptable, .notAFile, .unmarked, .webContent: false
        }
    }
}
