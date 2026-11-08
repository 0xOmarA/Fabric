package import AppKit
package import FabricCore
internal import CoreImage
internal import FabricPresentation
internal import FabricVoIP
internal import QuartzCore

/// The content of the call window (DESIGN.md 3.25.4): Slack's huddle window rebuilt in Liquid Glass.
///
/// The video window shows the peer's video full bleed on the dark `callStage`, the [Name capsule] centred on the
/// traffic lights' line, the tiles stacked from the bottom leading corner, the `mediaDim` scrims, and the centred row
/// of 44 pt clear-glass circles with the red labelled End at its trailing end. The audio window shows the peer's 96 pt
/// avatar, the name and the status above a centred row of regular-glass circles. The ended window shows the avatar,
/// the name and how the call ended over Close and Call Back.
///
/// The controller applies `CallWindowContent` values and nothing else: it keeps its controls, changes their state as
/// the content changes, attaches the engine's pictures once per media session, and turns a press into a request to
/// `CallActions`. It never creates, mutes or ends a session by itself, so closing the window cannot end a call (V4);
/// the next content arrives from the registry's snapshots.
package final class CallViewController: NSViewController {
    /// What the window shows now.
    package private(set) var content: CallWindowContent
    /// What a press asks for.
    private let actions: any CallActions
    /// The pictures of the engine.
    private let surfaces: any CallVideoSurfaces
    /// The device menu.
    private let deviceMenu: CallDeviceMenu
    /// Where the more menu opens.
    private let menus: any MenuPresenting
    /// The names shown for the other side.
    private let labels: any CallLabels
    /// What the name capsule's press asks for: the call's conversation in the main window.
    private let showConversation: (RoomId) -> Void
    /// The tasks a press starts; they end with the window.
    private let tasks = ModelTasks()
    /// The root view, which lays the window out.
    private let stage = CallStageView()
    /// The holder of the full-bleed remote picture.
    private let remoteHolder = NSView()
    /// The still, blurred last frame while the call is held.
    private let heldStill = NSImageView()
    /// The `mediaDim` over the held frame.
    private let heldDim = NSView()
    /// The held label.
    private let heldLabel = NSTextField(labelWithString: "")
    /// The peer's large avatar.
    private let avatar = AvatarView(side: CallWindowLayout.avatar, surface: .card)
    /// The name under the avatar in the audio and ended windows.
    private let nameLabel = NSTextField(labelWithString: "")
    /// The status line.
    private let statusLabel = NSTextField(labelWithString: "")
    /// The scrim along the top.
    private let topScrim = ScrimView(edge: .top)
    /// The scrim along the bottom.
    private let bottomScrim = ScrimView(edge: .bottom)
    /// The name capsule's glass container.
    private let nameHost = NSGlassEffectContainerView()
    /// The name capsule.
    private var nameCapsule: NameCapsule!
    /// The control row's glass container: the circles and End, `spacing = 0` so each reads as its own control.
    private let rowHost = NSGlassEffectContainerView()
    /// The control row's content.
    private let rowContent = NSView()
    /// The circles, by control.
    private var circles: [CallControl: CallControlCircle] = [:]
    /// End.
    private var endButton: CallGlassButton!
    /// The ended window's glass container.
    private let endedHost = NSGlassEffectContainerView()
    /// The ended window's content.
    private let endedContent = NSView()
    /// The ended window's Close and Call Back.
    private var endedButtons: [CallControl: CallGlassButton] = [:]
    /// The tiles, by kind.
    private var tiles: [CallTile: CallTileView] = [:]
    /// The media session whose pictures are attached.
    private var attached: MediaSessionID?
    /// The engine's remote camera view, once attached.
    private var remoteCamera: NSView?
    /// The engine's remote screen view, once attached.
    private var remoteScreen: NSView?
    /// Whether the window can be seen.
    private var visibility = WindowVisibility.hidden
    /// Whether the video window's controls, name capsule and scrims show (3.25.4's controls hiding).
    package private(set) var controlsShown = true
    /// The distance from the window's top to the traffic lights' centre line, which the window sets.
    package var titleCentre: CGFloat = 16 {
        didSet { stage.needsLayout = true }
    }
    /// Closes the window: the ended window's Close and Escape.
    package var closeWindow: () -> Void = {}

    /// A controller for `content`; presses go to `actions`, and the name capsule's press to `showConversation`.
    package init(
        content: CallWindowContent, actions: any CallActions, surfaces: any CallVideoSurfaces, deviceMenu: CallDeviceMenu,
        menus: any MenuPresenting, labels: any CallLabels, showConversation: @escaping (RoomId) -> Void = { _ in }
    ) {
        self.content = content
        self.actions = actions
        self.surfaces = surfaces
        self.deviceMenu = deviceMenu
        self.menus = menus
        self.labels = labels
        self.showConversation = showConversation
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The button of `control`, once the view is loaded.
    package func button(for control: CallControl) -> CallControlButton? {
        loadViewIfNeeded()
        if control == .hangUp {
            return endButton
        }
        return circles[control]?.button ?? endedButtons[control]
    }

    /// The circle of `control`, once the view is loaded.
    package func circle(for control: CallControl) -> CallControlCircle? {
        loadViewIfNeeded()
        return circles[control]
    }

    /// The controls of the row as drawn, leading to trailing, with their frames in the window's content coordinates.
    package var drawnRow: [(control: CallControl, frame: CGRect)] {
        loadViewIfNeeded()
        stage.layoutSubtreeIfNeeded()
        let shown = content.controls.compactMap { state -> (CallControl, CGRect)? in
            if state.control == .hangUp {
                return endButton.isHidden ? nil : (.hangUp, endButton.convert(endButton.bounds, to: stage))
            }
            guard let circle = circles[state.control], !circle.isHidden else {
                return nil
            }
            return (state.control, circle.convert(circle.bounds, to: stage))
        }
        return shown.sorted { $0.1.minX < $1.1.minX }.map { (control: $0.0, frame: $0.1) }
    }

    /// The status line, once the view is loaded.
    package var statusText: String {
        loadViewIfNeeded()
        return statusLabel.stringValue
    }

    /// The name shown for the other side, once the view is loaded.
    package var nameText: String {
        loadViewIfNeeded()
        return nameLabel.stringValue
    }

    /// The name capsule's words, once the view is loaded.
    package var nameCapsuleText: String {
        loadViewIfNeeded()
        return nameCapsule.words.stringValue
    }

    /// The held label's words, empty while nobody holds the call.
    package var heldText: String {
        loadViewIfNeeded()
        return heldLabel.isHidden ? "" : heldLabel.stringValue
    }

    /// The window's title: "Call with Ava Chen".
    package var windowTitle: String {
        CallStrings.windowTitle(with: name)
    }

    /// The tiles shown, bottom to top, then the peer's.
    package var shownTiles: [CallTile] {
        loadViewIfNeeded()
        return content.tiles.filter { tiles[$0]?.isHidden == false }
    }

    /// The more menu as it opens now: Hold Call or Resume Call where the call can renegotiate, a separator, then the
    /// device menu.
    package func makeMoreMenu() -> NSMenu {
        let menu = deviceMenu.makeMenu()
        guard let hold = content.holdItem else {
            return menu
        }
        let item = NSMenuItem(title: hold.title, action: #selector(holdChosen(_:)), keyEquivalent: "")
        item.target = self
        item.isEnabled = hold.enabled
        menu.autoenablesItems = false
        menu.insertItem(.separator(), at: 0)
        menu.insertItem(item, at: 0)
        return menu
    }

    /// Builds the window's views.
    override package func loadView() {
        stage.onLayout = { [weak self] in self?.layoutStage() }
        stage.frame = CGRect(origin: .zero, size: CallWindowLayout.videoSize)
        stage.setAccessibilityRole(.group)
        remoteHolder.wantsLayer = true
        remoteHolder.setAccessibilityElement(true)
        remoteHolder.setAccessibilityRole(.image)
        heldStill.imageScaling = .scaleAxesIndependently
        heldStill.setAccessibilityElement(false)
        heldDim.wantsLayer = true
        heldLabel.font = CallType.held
        heldLabel.alignment = .center
        heldLabel.lineBreakMode = .byTruncatingTail
        nameLabel.font = CallType.windowName
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail
        statusLabel.font = CallType.status
        statusLabel.alignment = .center
        statusLabel.lineBreakMode = .byTruncatingTail
        nameCapsule = NameCapsule { [weak self] in
            guard let self else {
                return
            }
            showConversation(content.facts.room)
        }
        let nameContent = NSView()
        nameContent.addSubview(nameCapsule)
        nameHost.spacing = 0
        nameHost.contentView = nameContent
        nameHost.identifier = CallRegion.controls
        rowHost.spacing = 0
        rowHost.contentView = rowContent
        endedHost.spacing = 0
        endedHost.contentView = endedContent
        endedHost.identifier = CallRegion.endedActions
        let press: (CallControl) -> Void = { [weak self] control in self?.perform(control) }
        for control in [CallControl.microphone, .camera, .screenShare, .more] {
            let state = content.state(of: control) ?? CallControlState(control: control, availability: .available, reading: .notAToggle)
            let circle = CallControlCircle(state: state, style: .clear, onPress: press)
            circles[control] = circle
            rowContent.addSubview(circle)
        }
        endButton = CallGlassButton(
            state: CallControlState(control: .hangUp, availability: .available, reading: .notAToggle), shape: .capsule, tint: .primary(.destructiveFill),
            glyphSize: 15, font: CallType.end, spacing: 6, onPress: press)
        rowContent.addSubview(endButton)
        endedButtons[.close] = CallGlassButton(
            state: CallControlState(control: .close, availability: .available, reading: .notAToggle), shape: .capsule, tint: .none, glyphSize: 13,
            font: CallType.capsuleButton, spacing: 6, onPress: press)
        endedButtons[.callBack] = CallGlassButton(
            state: CallControlState(control: .callBack, availability: .available, reading: .notAToggle), shape: .capsule,
            tint: .primary(.primaryGreen), glyphSize: 13, font: CallType.capsuleButton, spacing: 6, onPress: press)
        endedButtons.values.forEach { endedContent.addSubview($0) }
        endedButtons[.callBack]?.keyEquivalent = "\r"
        endedButtons[.close]?.keyEquivalent = "\u{1b}"
        for kind in [CallTile.sharePreview, .selfCamera, .peerCamera] {
            let tile = CallTileView(kind: kind)
            tile.isHidden = true
            tiles[kind] = tile
        }
        [remoteHolder, heldStill, heldDim, avatar, heldLabel, nameLabel, statusLabel].forEach(stage.addSubview)
        tiles.values.forEach(stage.addSubview)
        [topScrim, bottomScrim, nameHost, rowHost, endedHost].forEach(stage.addSubview)
        view = stage
        show(content)
    }

    /// Starts quality sampling while the window is on screen.
    override package func viewDidAppear() {
        super.viewDidAppear()
        visibility = .visible
        sampleQuality()
    }

    /// Stops quality sampling when the window goes away.
    override package func viewDidDisappear() {
        super.viewDidDisappear()
        visibility = .hidden
        sampleQuality()
    }

    /// Applies new content.
    package func apply(_ content: CallWindowContent) {
        self.content = content
        if isViewLoaded {
            show(content)
        }
    }

    /// Shows or hides the video window's control row, name capsule and scrims (3.25.4's controls hiding); the audio
    /// and ended windows' controls never hide.
    package func setControlsShown(_ shown: Bool) {
        controlsShown = shown
        if isViewLoaded {
            show(content)
        }
    }

    /// Asks for what a press of `control` means in the current content.
    package func perform(_ control: CallControl) {
        let facts = content.facts
        let room = facts.room
        let actions = actions
        switch control {
        case .microphone:
            let next: MuteState = facts.microphone == .muted ? .unmuted : .muted
            tasks.spawn { await actions.setMute(.microphone, next, in: room) }
        case .camera:
            if facts.streams.cameraTrack {
                let next: MuteState = facts.camera == .muted ? .unmuted : .muted
                tasks.spawn { await actions.setMute(.camera, next, in: room) }
            } else {
                tasks.spawn { await actions.turnOnCamera(in: room) }
            }
        case .screenShare:
            let sharing = facts.streams.sharing
            tasks.spawn { await actions.setSharing(!sharing, in: room) }
        case .hangUp:
            tasks.spawn { await actions.hangUp(in: room) }
        case .answer:
            tasks.spawn { await actions.answer(in: room) }
        case .decline:
            tasks.spawn { await actions.decline(in: room) }
        case .more:
            if let anchor = circles[.more]?.button {
                menus.show(makeMoreMenu(), below: anchor)
            }
        case .close:
            closeWindow()
        case .callBack:
            tasks.spawn { await actions.callBack(in: room) }
        }
    }

    /// The more menu's hold item: holds or resumes the call.
    @objc private func holdChosen(_ sender: Any?) {
        guard let hold = content.holdItem else {
            return
        }
        let room = content.facts.room
        let actions = actions
        tasks.spawn { await actions.setHold(!hold.resumes, in: room) }
    }

    /// The peer's name.
    private var name: UserText {
        labels.name(of: content.facts.counterpart, in: content.facts.room)
    }

    /// The peer's avatar.
    private var face: AvatarContent {
        labels.avatar(of: content.facts.counterpart, in: content.facts.room)
    }

    /// Shows the content: the layout's parts, the words, the controls and the pictures.
    private func show(_ content: CallWindowContent) {
        let name = name
        let layout = content.layout
        let video = layout == .video
        stage.setAccessibilityLabel(CallStrings.windowTitle(with: name))
        avatar.show(face)
        nameLabel.stringValue = name.revealForDisplay()
        statusLabel.stringValue = content.statusLine.text(name: name)
        nameCapsule.show(content.nameCapsule.text(name: name), face: face)
        for (control, circle) in circles {
            if let state = content.state(of: control) {
                circle.apply(state)
                circle.isHidden = false
                circle.style = video ? .clear : .regular
            } else {
                circle.isHidden = true
            }
        }
        endButton.isHidden = content.state(of: .hangUp) == nil
        for (control, button) in endedButtons {
            if let state = content.endedActions.first(where: { $0.control == control }) {
                button.apply(state)
                button.isHidden = false
            } else {
                button.isHidden = true
            }
        }
        rowHost.identifier = video ? CallRegion.controls : CallRegion.audioControls
        rowHost.isHidden = layout == .ended || (video && !controlsShown)
        endedHost.isHidden = layout != .ended
        nameHost.isHidden = !video || !controlsShown
        topScrim.isHidden = !video || !controlsShown
        bottomScrim.isHidden = !video || !controlsShown
        nameLabel.isHidden = video
        attachPictures(content)
        showStage(content, name: name)
        stage.needsLayout = true
        sampleQuality()
    }

    /// Shows the video window's stage: the remote picture, the avatar with the status while waiting, the held label,
    /// and the tiles.
    private func showStage(_ content: CallWindowContent, name: UserText) {
        let video = content.layout == .video
        let stageArea = video ? content.stage : .waiting
        remoteCamera?.isHidden = true
        remoteScreen?.isHidden = true
        switch stageArea {
        case .camera:
            place(remoteCamera, in: remoteHolder)
            remoteCamera?.isHidden = false
            remoteHolder.setAccessibilityLabel(CallStrings.peerCamera(name))
        case .screen:
            place(remoteScreen, in: remoteHolder)
            remoteScreen?.isHidden = false
            remoteHolder.setAccessibilityLabel(CallStrings.peerScreen(name))
        case .cameraOff:
            remoteHolder.setAccessibilityLabel(CallStrings.peerCameraOff(name))
        case .waiting:
            remoteHolder.setAccessibilityLabel(nil)
        }
        let picture = video && (stageArea == .camera || stageArea == .screen)
        remoteHolder.isHidden = !picture
        avatar.isHidden = picture
        statusLabel.isHidden = video && stageArea != .waiting
        let held = content.held.map { $0.text(name: name) }
        heldLabel.stringValue = held ?? ""
        heldLabel.isHidden = !video || held == nil
        let blurred = picture && held != nil
        heldStill.isHidden = !blurred
        heldDim.isHidden = !blurred
        if blurred {
            heldStill.image = Self.blurredStill(of: remoteHolder)
        }
        for (kind, tile) in tiles {
            let shown = video && content.tiles.contains(kind)
            tile.isHidden = !shown
            tile.alphaValue = content.held == nil ? 1 : 0.5
        }
        if content.tiles.contains(.peerCamera) {
            tiles[.peerCamera]?.show(remoteCamera)
            remoteCamera?.isHidden = false
            tiles[.peerCamera]?.setAccessibilityLabel(CallStrings.peerCamera(name))
        }
        heldDim.layer?.backgroundColor = FabricColor.color(.mediaDim).cgColor
        stage.layer?.backgroundColor = FabricColor.color(.callStage).cgColor
    }

    /// Puts `picture` full bleed in `holder`, moving it out of a tile.
    private func place(_ picture: NSView?, in holder: NSView) {
        guard let picture, !holder.subviews.contains(picture) else {
            return
        }
        picture.removeFromSuperview()
        picture.frame = holder.bounds
        picture.autoresizingMask = [.width, .height]
        holder.addSubview(picture)
    }

    /// Lays the window out for the content's layout and the view's size.
    private func layoutStage() {
        let size = stage.bounds.size
        let circlesShown = content.controls.filter { $0.control != .hangUp }.map(\.control)
        let layout = CallWindowLayout(size: size, layout: content.layout, circles: circlesShown.count, titleCentre: titleCentre)
        for (index, control) in circlesShown.enumerated() where index < layout.circles.count {
            circles[control]?.frame = layout.circles[index]
        }
        endButton.frame = layout.end
        rowHost.frame = stage.bounds
        rowContent.frame = rowHost.bounds
        remoteHolder.frame = stage.bounds
        heldStill.frame = stage.bounds
        heldDim.frame = stage.bounds
        topScrim.frame = CGRect(x: 0, y: size.height - CallWindowLayout.topScrim, width: size.width, height: CallWindowLayout.topScrim)
        bottomScrim.frame = CGRect(x: 0, y: 0, width: size.width, height: CallWindowLayout.bottomScrim)
        avatar.frame = layout.avatar
        let nameHeight = ceil(nameLabel.fittingSize.height)
        let statusHeight = ceil(statusLabel.fittingSize.height)
        let textWidth = max(0, size.width - 32)
        nameLabel.frame = CGRect(x: 16, y: layout.avatar.minY - CallWindowLayout.avatarGap - nameHeight, width: textWidth, height: nameHeight)
        let statusTop = content.layout == .video ? layout.avatar.minY - CallWindowLayout.avatarGap : nameLabel.frame.minY - CallWindowLayout.nameGap
        statusLabel.frame = CGRect(x: 16, y: statusTop - statusHeight, width: textWidth, height: statusHeight)
        let heldHeight = ceil(heldLabel.fittingSize.height)
        let heldY = avatar.isHidden ? ((size.height - heldHeight) / 2).rounded() : layout.avatar.minY - CallWindowLayout.avatarGap - heldHeight
        heldLabel.frame = CGRect(x: 16, y: heldY, width: textWidth, height: heldHeight)
        let capsuleWidth = nameCapsule.fittingWidth
        nameHost.frame = CGRect(
            x: ((size.width - capsuleWidth) / 2).rounded(), y: (layout.titleCentreY - NameCapsule.height / 2).rounded(), width: capsuleWidth,
            height: NameCapsule.height)
        nameHost.contentView?.frame = nameHost.bounds
        nameCapsule.frame = nameHost.bounds
        let ended = [CallControl.close, .callBack].compactMap { control in endedButtons[control].flatMap { $0.isHidden ? nil : $0 } }
        let widths = ended.map { ceil($0.contentWidth) + 32 }
        let frames = CallWindowLayout.endedActions(widths: widths, size: size)
        endedHost.frame = stage.bounds
        endedContent.frame = endedHost.bounds
        for (button, frame) in zip(ended, frames) {
            button.frame = frame
        }
        let stacked = content.tiles.filter { $0 != .peerCamera }
        for (tile, frame) in zip(stacked, CallWindowLayout.stackedTiles(count: stacked.count, size: size)) {
            tiles[tile]?.frame = frame
        }
        tiles[.peerCamera]?.frame = CallWindowLayout.peerTile(size: size)
    }

    /// Attaches the remote pictures and the local previews of the call's media session once.
    private func attachPictures(_ content: CallWindowContent) {
        guard attached != content.facts.session else {
            return
        }
        attached = content.facts.session
        remoteCamera?.removeFromSuperview()
        remoteScreen?.removeFromSuperview()
        remoteCamera = nil
        remoteScreen = nil
        tiles.values.forEach {
            $0.show(nil)
            $0.show(layer: nil)
        }
        guard let session = content.facts.session else {
            return
        }
        remoteCamera = surfaces.remoteVideo(for: session)
        remoteScreen = surfaces.remoteScreen(for: session)
        for remote in [remoteCamera, remoteScreen].compactMap(\.self) {
            remote.setAccessibilityElement(false)
            remote.isHidden = true
            place(remote, in: remoteHolder)
        }
        tiles[.selfCamera]?.show(layer: surfaces.localPreview(for: session))
        tiles[.sharePreview]?.show(surfaces.screenPreview(for: session))
    }

    /// Tells the engine whether the window can be seen.
    private func sampleQuality() {
        guard let session = content.facts.session else {
            return
        }
        surfaces.setQualitySampling(visibility, for: session)
    }

    /// The remote picture as it is now, held still and blurred (a Gaussian blur of the image, not a material), for the
    /// held state (3.25.8).
    private static func blurredStill(of view: NSView) -> NSImage? {
        guard view.bounds.width > 0, view.bounds.height > 0, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let image = rep.cgImage else {
            return nil
        }
        let input = CIImage(cgImage: image)
        let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: 24).cropped(to: input.extent)
        guard let output = CIContext().createCGImage(blurred, from: input.extent) else {
            return nil
        }
        return NSImage(cgImage: output, size: view.bounds.size)
    }
}

/// The call window's root view: the dark `callStage`, laid out by its controller.
final class CallStageView: NSView {
    /// Lays the stage's parts out.
    var onLayout: () -> Void = {}

    /// A layer-backed stage.
    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Asks the controller to lay the parts out.
    override func layout() {
        super.layout()
        onLayout()
    }
}
