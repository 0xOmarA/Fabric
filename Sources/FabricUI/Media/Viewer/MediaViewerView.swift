package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricStrings

/// Supplies account pictures, localization, and application design roles to the viewer component.
@MainActor
package final class MediaViewerView: MediaViewerPane {
    /// The shared avatar binds the currently displayed sender.
    private let senderPicture = AvatarView(side: MediaViewerMetrics.avatarSide, surface: .card)
    /// The pointing hand over Play and Stop, as every other button of the window shows.
    private let playHand = PointerHand()
    /// The request's current phase, including the finishing step.
    package private(set) var phase: MediaViewerPhase = .loading(.waiting)

    /// An empty viewer with the main window's keyboard and accessibility policies.
    package init() {
        super.init(
            avatar: senderPicture, controlTitle: Self.controlTitle, playTitle: MediaStrings.viewerPlay, stopTitle: L10n.mediaTileStopAnimation(),
            loadingTitle: MediaStrings.viewerLoading,
            waitingForDownload: MediaStrings.viewerAvailableAfterDownload, makeButton: { ViewerToolButton() },
            symbol: { name, size, weight in
                guard let name = SymbolName(rawValue: name) else { return nil }
                return FabricSymbol.image(SymbolUse(name, size, weight == .semibold ? .semibold : .regular))
            },
            fonts: MediaViewerFonts(
                title: FabricFont.font(size: MediaViewerMetrics.primaryType, weight: .black, design: .standard),
                secondary: FabricFont.font(size: MediaViewerMetrics.subtitleType, weight: .regular, design: .standard),
                failure: FabricFont.font(size: MediaViewerMetrics.primaryType, weight: .semibold, design: .standard)),
            palette: Self.palette, placeEdge: Self.placeEdge, afterAnswering: TimelineMessageElement.afterAnswering)
        KeyStopButton.installShellInput(on: playButton, pointerHand: playHand)
        fitCommandChanged = { [weak self] action in self?.updateFitHint(action) }
        ShortcutBindings.shared.observe(self) { [weak self] in self?.refreshShortcuts() }
        refreshShortcuts()
    }

    /// Prefer a viewer-specific binding, with the same window fallbacks as keyDown.
    private func hint(_ action: MediaViewerCommand, on button: NSButton, fallback: ShortcutCommand? = nil, above: Bool = true) {
        guard let command = SearchCallFileShortcuts.viewerControls.first(where: { $0.1 == action })?.0 else { return }
        let keys = ShortcutBindings.shared.shownKeys(for: command)
        button.slackTooltip = ShortcutCatalog.tooltip(
            for: keys.isEmpty ? (fallback ?? command) : command, title: Self.controlTitle(action), placement: above ? .above : nil)
    }

    /// Describes the next fit or actual-size action as the image scale changes.
    private func updateFitHint(_ action: MediaViewerCommand) {
        hint(action, on: fitButton, fallback: action == .actualSize ? WindowShortcuts.actualSize : nil)
    }

    /// Rebuilds viewer hints from the current key bindings.
    private func refreshShortcuts() {
        hint(.close, on: closeButton, fallback: WindowShortcuts.closeWindow, above: false)
        hint(.previous, on: previousButton, above: false)
        hint(.next, on: nextButton, above: false)
        hint(.rotate, on: rotateButton)
        hint(.zoomIn, on: zoomInButton, fallback: WindowShortcuts.bigger)
        hint(.zoomOut, on: zoomOutButton, fallback: WindowShortcuts.smaller)
        updateFitHint(picture.zoom?.isFitted == false ? .zoomToFit : .actualSize)
        hint(.save, on: saveButton)
        hint(.copy, on: copyButton)
        hint(.share, on: shareButton)
        hint(.more, on: moreButton)
    }

    private(set) var transport: VideoPlaybackBar?

    func showTransport(_ bar: VideoPlaybackBar?) {
        transport = bar
        showPlaybackControls(bar)
    }

    /// The adapter requires the live picture and design dependencies.
    package required init?(coder: NSCoder) { nil }

    /// Binds a sender and opens the item with the actions the source offers.
    package func show(
        _ item: MediaViewerItem, preview: CGImage?, position: Int, count: Int, hasPrevious: Bool, hasNext: Bool,
        avatars: (any RoomAvatarImages)? = nil, room: RoomId? = nil, actions: Set<MediaViewerCommand> = [.save, .copy],
        place: MediaViewerPlace? = nil
    ) {
        senderPicture.show(person: item.sender, photo: item.media.header.senderAvatar, in: room, from: avatars)
        let isImage = item.kind == .image
        let content = MediaViewerContent(
            name: item.fileName,
            subtitle: place.map { L10n.mediaViewerTimePlaceAndFile(time: item.time, place: $0.name, file: item.fileName) }
                ?? L10n.mediaViewerTimeAndFile(time: item.time, file: item.fileName),
            accessibilityLabel: isImage ? L10n.mediaViewerLabel(name: item.fileName) : L10n.mediaViewerVideoLabel(name: item.fileName),
            caption: item.media.caption.map { _ in item.media.body.revealForDisplay() },
            size: item.declaredSize?.cgSize, isImage: isImage,
            failureTitle: isImage ? MediaStrings.viewerFailedPicture : MediaStrings.viewerFailedVideo,
            actions: isImage ? actions : actions.subtracting([.copy]),
            zoomLabel: { zoom in
                zoom.isFitted ? MediaStrings.viewerFitted : L10n.mediaViewerZoomed(percent: Int((zoom.scale * 100).rounded()))
            },
            placeLabel: { L10n.mediaViewerPosition(position: $0, count: $1) },
            heading: item.media.header.senderLabel.userText.revealForDisplay(), place: place)
        phase = .loading(.waiting)
        show(content, preview: preview, position: position, count: count, hasPrevious: hasPrevious, hasNext: hasNext)
    }

    /// Delivers an original and updates the public request phase.
    package func showDecodedOriginal(_ pixels: CGImage, animated: NSImage?, reducesMotion: Bool, autoplay: Bool) {
        showOriginal(animated ?? NSImage(cgImage: pixels, size: .zero), pixels: pixels, reducesMotion: reducesMotion, autoplay: autoplay)
        phase = .shown
    }

    /// Maps transport progress and failures to their presentation states.
    package func update(_ phase: MediaViewerPhase, saveWithoutPreview: Bool = false) {
        self.phase = phase
        switch phase {
        case .loading(.waiting): display(.loading(nil))
        case .loading(.downloading(let fraction)): display(.loading(fraction))
        case .loading(.finishing): display(.loading(1))
        case .shown: display(.shown)
        case .failed(let reason, let canRetry): display(.failed(reason: reason, canRetry: canRetry), saveWithoutPreview: saveWithoutPreview)
        }
    }

    /// The labels used by the native buttons, tooltips and accessibility actions.
    private static func controlTitle(_ command: MediaViewerCommand) -> String {
        switch command {
        case .close: MediaStrings.viewerClose
        case .previous: MediaStrings.viewerPrevious
        case .next: MediaStrings.viewerNext
        case .zoomIn: MediaStrings.viewerZoomIn
        case .zoomOut: MediaStrings.viewerZoomOut
        case .actualSize: MediaStrings.viewerActualSize
        case .zoomToFit: MediaStrings.viewerZoomToFit
        case .rotate: L10n.mediaViewerRotate()
        case .tryAgain: MediaStrings.viewerTryAgain
        case .save: MediaStrings.viewerSave
        case .copy: MediaStrings.viewerCopy
        case .share: MediaStrings.viewerShare
        case .more: MediaStrings.viewerMore
        }
    }

    /// Resolves contrast explicitly because offscreen drawing does not adopt the machine's setting.
    private static func palette(_ appearance: NSAppearance, increased: Bool) -> MediaViewerPalette {
        let design = DesignAppearance(appearance, contrast: increased ? .increased : .standard)
        return MediaViewerPalette(
            backdrop: FabricColor.resolved(.viewerBackdrop, in: design).color,
            text: FabricColor.resolved(.viewerText, in: design).color,
            secondaryText: FabricColor.resolved(.viewerSecondaryText, in: design).color,
            progressTrack: FabricColor.resolved(.viewerProgressTrack, in: design).color,
            playFill: FabricColor.resolved(.mediaDim, in: design).color,
            opaqueGlass: FabricColor.resolved(.floatingPillOpaque, in: design).color,
            glassEdge: FabricColor.resolved(.hairline, in: design).color, increasedContrast: increased)
    }

    /// Uses the same inward edge as the other reduced-transparency glass controls.
    private static func placeEdge(on view: NSView, radius: CGFloat, colour: NSColor?) {
        guard let layer = view.layer else { return }
        let installed = layer.sublayers?.lazy.compactMap { $0 as? InsideEdgeLayer }.first
        guard let edge = installed ?? colour.map({ _ in InsideEdgeLayer() }) else { return }
        if installed == nil { layer.addSublayer(edge) }
        edge.place(in: view.bounds, radius: radius, width: MediaViewerMetrics.opaqueGlassEdge, colour: colour?.cgColor)
    }
}

/// Give the flat viewer tools the shell's reachable hover. Glass arrows keep their native feedback.
@MainActor
private final class ViewerToolButton: KeyStopButton, PointerHoverable {
    /// Tracks the visible portion of this tool as the viewer resizes.
    private let pointer = PointerHover()
    /// Whether the tool should draw its hover background.
    private var hovered = false

    /// Keeps the hover region aligned with the current button frame.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if !isBordered { pointer.install(on: self) }
    }

    /// Updates the tool’s appearance when the pointer crosses its edge.
    func pointerHoverChanged(_ hovered: Bool) {
        self.hovered = hovered
        needsDisplay = true
    }

    /// Draws interaction feedback behind the tool icon.
    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && !isBordered && (hovered || isHighlighted) {
            let radius = MediaViewerMetrics.zoomRadius
            (contentTintColor ?? .white).withAlphaComponent(isHighlighted ? 0.22 : 0.13).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        super.draw(dirtyRect)
    }
}

/// The model's size of an AppKit size.
extension MediaViewerSize {
    /// The size as AppKit measures it.
    var cgSize: CGSize {
        CGSize(width: width, height: height)
    }
}
/// A sender's label as the viewer's header writes it.
extension SenderLabel {
    /// The label as user text, for strings that isolate it.
    var userText: UserText {
        switch self {
        case .named(let name): name
        case .userId(let user): UserText(user.rawValue)
        }
    }
}
