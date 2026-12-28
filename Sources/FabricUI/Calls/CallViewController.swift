package import AppKit
package import FabricComponents
package import FabricCore
internal import CoreImage
internal import FabricPresentation
internal import FabricTextLayout
package import FabricVoIP
internal import QuartzCore

/// The content of the call window (DESIGN.md 3.25.4): Slack's huddle window, large and small.
///
/// The large window (`huddles/013`) is the aubergine stage between Slack's two gradient bands: the title band with the
/// centred outlined headphones and "Call with Ava Chen" and the size button at its trailing end, and the control band
/// with the row of 47 pt rounded squares (the microphone and the camera splits with their chevrons) centred on the window
/// and the red Leave at its trailing end. The stage shows this side's and the peer's tiles side by side, equal and
/// square, with their name pills, or the peer's shared screen with the small tiles. The small window is Slack's current
/// mini window (`huddles/031`): the title on its band, the stage panel with the two 78 pt tiles, and the large window's
/// row in small, 40 pt rounded squares with the two splits and a rounded Leave, on the same gradients. The ended window
/// shows the peer, how the call ended, and Close and Call Back. The status pill on the stage's top leading corner reads
/// the call's state and duration.
///
/// The controller applies `CallWindowContent` values and nothing else: it keeps its controls, changes their state as
/// the content changes, attaches the engine's pictures once per media session, and turns a press into a request to
/// `CallActions`. It never creates, mutes or ends a session by itself, so closing the window cannot end a call (V4);
/// the next content arrives from the registry's snapshots.
package final class CallViewController: ProgrammaticViewController {
    /// What the window shows now.
    package private(set) var content: CallWindowContent
    /// What a press asks for.
    private let actions: any CallActions
    /// The pictures of the engine.
    private let surfaces: any CallVideoSurfaces
    private let deviceMenu: CallDeviceMenu
    /// Where the more menu opens.
    private let menus: any MenuPresenting
    /// The names shown for the other side and this side.
    private let labels: any CallLabels
    /// What the title's press asks for: the call's conversation in the main window.
    private let showConversation: (RoomId) -> Void
    /// Where the screen recording alert shows.
    private let alerts: any CallAlertPresenting
    /// Where a failure text is announced.
    private let poster: any AccessibilityPosting
    /// The clock a failure text's 3 s run on; without one the text stays until the next failure or press.
    private let clock: OpenedClock?
    /// The tracked activity of the failure text's 3 s, so a test reads the text right after moving the clock.
    private let activity: Activity?
    /// The share the screen share control started or stopped and is waiting for (3.25.5's temporary state).
    package private(set) var shareProgress: ShareProgress?
    /// The failure text shown for 3 s in the title (3.25.5), and which showing it is.
    package private(set) var failureText: String?
    /// Counts the failure texts shown, so the end of an older one's 3 s leaves a newer one in place.
    private var failureCount = 0
    /// Whether the failure text shown is one an ended window shows: Call Back's refusal, made after the end. Any other
    /// failure text belongs to the call and goes once it ended, which the ended window says.
    private var failureAfterTheEnd = false
    /// Whether the ended window is waiting for the result of Call Back.
    private var placingCallBack = false
    /// The mute state the latest press of the microphone or the camera asked for, kept until that press's request ended:
    /// the control reads it, and a second press toggles from it, not from content the registry's next snapshot has not
    /// caught up with yet.
    private var requestedMute: [LocalTrackKind: MuteState] = [:]
    /// The number of the latest press of each track, so the end of an older press's request leaves a newer one's state.
    private var mutePresses: [LocalTrackKind: Int] = [:]
    /// The tasks a press starts; they end with the window.
    private let tasks = ModelTasks()
    /// The root view, which lays the window out.
    private let stage = CallStageView(heldFont: CallType.held, endedFont: CallType.status) {
        /// The system appearance used to resolve the stage's roles.
        let appearance = DesignAppearance($0)
        return (FabricColor.resolved(.callStage, in: appearance).color, FabricColor.resolved(.callBandDark, in: appearance).color,
                FabricColor.resolved(.onPrimary, in: appearance).color, FabricColor.resolved(.mediaDim, in: appearance).color)
    }
    private let titleBand = CallBandView(shade: .lightLeading, colours: CallType.bandColours)
    private let controlBand = CallBandView(shade: .darkLeading, colours: CallType.bandColours)
    private let titleView = CallTitleView(
        button: CallPressableButton(frame: .zero), tooltip: CallStrings.showConversation,
        appearance: { size in
            (
                FabricFont.font(size: size, weight: .bold, design: .standard),
                SlackGlyph.headphones.image(width: CallTitleView.glyphWidth(forWords: size), label: ""),
                FabricColor.color(.onPrimary)
            )
        })
    /// The size button at the title band's trailing end.
    package let sizeButton = CallPressableButton(frame: .zero)
    /// The separate title and status layer, which can dissolve without fading the stage.
    private let captions = CallOverlayView()
    private let statusPill = CallStatusPill()
    private let cameraIssue = FormKit.label("", font: FormKit.metaFont, ink: .bodyText, lines: 2)
    private let cameraSettings = ContentButton(title: "Camera Settings…", style: .smallOutlined)
    private let verifyAction = ContentButton(title: "Verify Identity…", style: .outlined)
    private let previewsButton = ContentButton(title: "Hide Participants", style: .smallOutlined)
    private var previewsCollapsed = false
    private var cameraPermissionRefused = false
    package var openCameraPrivacy: (() -> Void)?
    package var verifyPeer: ((UserId, String, RoomId) -> Void)?
    /// The small window's stage: Slack's mini window draws its stage as an inset panel between the title and the row.
    private var stageFill: NSView { stage.panel }
    /// The holder of the peer's shared screen in the large window.
    private var remoteHolder: NSView { stage.screen }
    /// The `mediaDim` over the held screen.
    private var heldDim: NSView { stage.heldVeil }
    private var heldLabel: NSTextField { stage.heldLabel }
    /// The participants' tiles of the stage, by role.
    private var participantTiles: [CallParticipantTile.Role: CallParticipantTile] = [:]
    /// The small tiles of a screen share, by kind.
    private var tiles: [CallTile: CallTileView] = [:]
    /// The control row: the controls and Leave, laid over the whole stage.
    private let row = CallOverlayView()
    /// The controls, by control.
    private var circles: [CallControl: CallControlCircle] = [:]
    private let leaveButton = CallFlatButton(
        state: CallControlState(control: .hangUp, availability: .available, reading: .notAToggle), look: .leave(radius: CallWindowLayout.controlRadius),
        words: CallStrings.leave)
    /// The ended window's peer.
    private let endedAvatar = AvatarView(side: CallWindowLayout.avatar, surface: .card)
    private var endedReason: NSTextField { stage.endedReason }
    /// The ended window's buttons, laid over the whole stage.
    private let endedRow = CallOverlayView()
    /// The ended window's Close and Call Back.
    private var endedButtons: [CallControl: CallFlatButton] = [:]
    /// The media session whose pictures are attached.
    private var attached: MediaSessionID?
    /// The keypad, while it is open, and the popover it shows in.
    package private(set) var keypad: CallKeypadController?
    /// Whether the call's audio carries tones as the more menu last read them from its media, until a newer report.
    private var checkedKeypad: KeypadAvailability?
    /// The popover of the open keypad.
    private var keypadPopover: NSPopover?
    /// Tones pressed and not yet handed to the call, in the order pressed; one task at a time sends them and ends when
    /// none is left, so an open keypad keeps no task waiting.
    private var pendingTones: [DialTone] = []
    /// Whether a task is sending `pendingTones`.
    private var sendingTones = false
    /// The engine's remote camera view, once attached.
    private var remoteCamera: NSView?
    /// The engine's remote screen view, once attached.
    private var remoteScreen: NSView?
    /// The current camera preview, for as long as this side is sending video.
    private var localPreview: CALayer?
    /// This side’s shared content while the tile is shown.
    private var screenPreview: CALayer?
    /// Whether the window can be seen.
    private var visibility = WindowVisibility.hidden
    /// Whether the large window's bands, controls and title show (3.25.4's controls hiding).
    package private(set) var controlsShown = true
    /// The controls whose menu is open now: More's, the microphone's and the camera's chevron's.
    private var openMenus: Set<CallControl> = []
    /// When the pointer last moved over the window, or the window last appeared, a menu closed or the size changed: the
    /// controls hide `controlsHide` after it.
    private var lastStir: ClockReading?
    /// Whether a task waits for the controls' `controlsHide`.
    private var waitingToHide = false
    /// How long the large window's controls stay with no pointer movement (3.25.4, `controlsHide`).
    package static let controlsHide = Duration.seconds(3)
    /// Whether an assistive technology that reaches the controls without the pointer runs now (VoiceOver, Full Keyboard
    /// Access, Switch Control): the controls then never hide (3.25.4), as a person who reaches them that way must find
    /// them where they were.
    package var assistiveTechnologyRuns: () -> Bool = {
        AssistiveTechnology.current.holdsControls
    }
    /// The display settings now: with Reduce Motion the controls hide and come back at once, without a fade.
    package var displayOptions: () -> DisplayOptions = {
        DisplayOptions.reading(.shared)
    }
    /// The fade of the large window's chrome under way, if one is.
    private var chromeFade: ChromeFade?
    /// Counts the fades started, so a frame of a fade that was replaced does nothing.
    private var fadeCount = 0
    /// The opacity the chrome is drawn at now: 1 at rest, between 0 and 1 while it fades.
    package private(set) var chromeOpacity: CGFloat = 1
    /// How often a fade redraws its opacity: 60 times a second.
    package static let fadeFrame = Duration.microseconds(16_667)
    /// The size the user chose with the size button for the rest of the call; nil follows the call's media.
    package private(set) var chosenSize: CallWindowSize?
    /// The stage's frame as laid out last.
    private var stageFrame = CGRect.zero
    /// How far the small window's size glyph stands above the traffic lights' line: Slack's 15 pt glyph spans 6.5 to 21 pt
    /// The distance from the window's top to the traffic lights' centre line, which the window sets.
    package var titleCentre: CGFloat = 16 {
        didSet { stage.needsLayout = true }
    }
    /// Closes the window: the ended window's Close and Escape.
    package var closeWindow: () -> Void = {}
    /// Told when the window's size changes, so the window takes the size's frame.
    package var sizeChanged: () -> Void = {}

    /// A controller for `content`; presses go to `actions`, and the title's press to `showConversation`.
    package init(
        content: CallWindowContent, actions: any CallActions, surfaces: any CallVideoSurfaces, deviceMenu: CallDeviceMenu,
        menus: any MenuPresenting, labels: any CallLabels, alerts: any CallAlertPresenting = RecordedCallAlerts(),
        poster: any AccessibilityPosting = SystemAccessibilityPoster(), time: TimeSource? = nil, showConversation: @escaping (RoomId) -> Void = { _ in }
    ) {
        self.poster = poster
        self.content = content
        self.actions = actions
        self.surfaces = surfaces
        self.deviceMenu = deviceMenu
        self.menus = menus
        self.labels = labels
        self.alerts = alerts
        clock = time.map { OpenedClock.continuous(of: $0) }
        activity = time?.activity
        self.showConversation = showConversation
        super.init()
    }

    /// The size the window shows: the one the user chose, else the large window for a call with video and the small
    /// one otherwise; an ended call shows the small window.
    package var windowSize: CallWindowSize {
        switch content.layout {
        case .ended: .small
        case .video: chosenSize ?? .large
        case .audio: chosenSize ?? .small
        }
    }

    /// The button of `control`, once the view is loaded.
    package func button(for control: CallControl) -> CallControlButton? {
        loadViewIfNeeded()
        if control == .hangUp {
            return leaveButton
        }
        return circles[control]?.button ?? endedButtons[control]
    }

    /// The control of `control`, once the view is loaded.
    package func circle(for control: CallControl) -> CallControlCircle? {
        loadViewIfNeeded()
        return circles[control]
    }

    /// Leave, once the view is loaded.
    package var leave: CallFlatButton {
        loadViewIfNeeded()
        return leaveButton
    }

    /// The tile of `role`, once the view is loaded.
    package func tile(_ role: CallParticipantTile.Role) -> CallParticipantTile? {
        loadViewIfNeeded()
        return participantTiles[role]
    }

    /// The tiles shown side by side, leading to trailing.
    package var shownParticipants: [CallParticipantTile.Role] {
        loadViewIfNeeded()
        stage.layoutSubtreeIfNeeded()
        return participantTiles.filter { !$0.value.isHidden }.sorted { $0.value.frame.minX < $1.value.frame.minX }.map(\.key)
    }

    /// The controls of the row as drawn, leading to trailing, with their frames in the window's content coordinates.
    package var drawnRow: [(control: CallControl, frame: CGRect)] {
        loadViewIfNeeded()
        stage.layoutSubtreeIfNeeded()
        guard !row.isHidden, content.layout != .ended else {
            return []
        }
        let shown = content.controls.compactMap { state -> (CallControl, CGRect)? in
            if state.control == .hangUp {
                return leaveButton.isHidden ? nil : (.hangUp, leaveButton.convert(leaveButton.bounds, to: stage))
            }
            guard let circle = circles[state.control], !circle.isHidden else {
                return nil
            }
            return (state.control, circle.convert(circle.bounds, to: stage))
        }
        return shown.sorted { $0.1.minX < $1.1.minX }.map { (control: $0.0, frame: $0.1) }
    }

    /// The bands and the stage as drawn, in the window's content coordinates; a hidden band is zero.
    package var drawnBands: (title: CGRect, controls: CGRect, stage: CGRect) {
        loadViewIfNeeded()
        stage.layoutSubtreeIfNeeded()
        return (titleBand.isHidden ? .zero : titleBand.frame, controlBand.isHidden ? .zero : controlBand.frame, stageFrame)
    }

    /// The status pill's words, once the view is loaded; the reason in the ended window.
    package var statusText: String {
        loadViewIfNeeded()
        return content.layout == .ended ? endedReason.stringValue : statusPill.words.stringValue
    }

    /// The name shown for the other side, once the view is loaded: the peer tile's pill.
    package var nameText: String {
        loadViewIfNeeded()
        return name.revealForDisplay()
    }

    /// The title's words, once the view is loaded.
    package var nameCapsuleText: String {
        loadViewIfNeeded()
        return titleView.text
    }

    /// Whether the title shows, once the view is loaded.
    package var titleShown: Bool {
        loadViewIfNeeded()
        return !titleView.isHidden
    }

    /// The held label's words, empty while nobody holds the call.
    package var heldText: String {
        loadViewIfNeeded()
        return heldLabel.isHidden ? "" : heldLabel.stringValue
    }

    /// The held label's frame on the stage.
    package var heldFrame: CGRect {
        loadViewIfNeeded()
        return heldLabel.frame
    }

    /// The space between the held label and the edges of what it sits on.
    static let heldInset = CallVisualMetrics.heldInset

    /// What the held label is centred on (3.25.8): the peer's tile while the tiles stand side by side, since the
    /// label says what happened to the peer's picture and must belong to one tile, never lie across the gap between
    /// two; the whole stage while the peer's screen fills it.
    static func heldArea(peerTile: CGRect?, stage: CGRect) -> CGRect {
        peerTile ?? stage
    }

    /// The window's title: "Call with Ava Chen".
    package var windowTitle: String {
        CallStrings.windowTitle(with: name)
    }

    /// The more menu as it opens now: Hold Call or Resume Call where the call can renegotiate, Show Keypad where the
    /// call's audio carries telephone tones (`keypad`, read from the call's media as the menu opens, else the last
    /// report), a separator, then the device menu.
    package func makeMoreMenu(keypad live: KeypadAvailability? = nil) -> NSMenu {
        checkedKeypad = live
        let menu = deviceMenu.makeMoreMenu()
        var items: [NSMenuItem] = []
        if let hold = content.holdItem {
            let item = NSMenuItem(title: hold.title, action: #selector(holdChosen(_:)), keyEquivalent: "")
            ShortcutBindings.shared.showKey(for: SearchCallFileShortcuts.toggleHold, in: item)
            item.target = self
            item.isEnabled = hold.enabled
            items.append(item)
        }
        if offersKeypad {
            let item = NSMenuItem(title: CallStrings.showKeypad, action: #selector(keypadChosen(_:)), keyEquivalent: "")
            ShortcutBindings.shared.showKey(for: SearchCallFileShortcuts.callKeypad, in: item)
            item.target = self
            items.append(item)
        }
        guard !items.isEmpty else {
            return menu
        }
        menu.autoenablesItems = false
        menu.insertItem(.separator(), at: 0)
        for item in items.reversed() {
            menu.insertItem(item, at: 0)
        }
        return menu
    }

    /// Whether the keypad is offered now: the call allows it and its audio carries tones, as the more menu last read
    /// them from the media, or else as the media last reported.
    private var offersKeypad: Bool {
        content.keypadAllowed && (checkedKeypad ?? content.keypadReported) == .available
    }

    /// Opens the keypad below the more control while the call offers it; an open keypad stays as it is.
    package func showKeypad() {
        loadViewIfNeeded()
        guard offersKeypad, keypad == nil else {
            return
        }
        let room = content.facts.room
        let keypad = CallKeypadController(cancel: { [weak self] in self?.closeKeypad() }) { [weak self] tone in
            self?.press(tone, in: room)
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = keypad
        popover.delegate = self
        self.keypad = keypad
        keypadPopover = popover
        showOpenMenus()
        let anchor: NSView = circles[.more]?.button ?? stage
        if FormKit.window(of: anchor) != nil {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        }
    }

    package func closeKeypad() {
        guard let popover = keypadPopover, popover.isShown else {
            forgetKeypad()
            return
        }
        popover.performClose(nil)
    }

    /// Routes the native Cancel command when the call panel still has the keyboard.
    override package func cancelOperation(_ sender: Any?) {
        guard keypad != nil else {
            super.cancelOperation(sender)
            return
        }
        closeKeypad()
    }

    /// Forgets the closed keypad; tones already pressed are still sent.
    private func forgetKeypad() {
        let wasOpen = keypad != nil
        keypadPopover = nil
        keypad = nil
        if wasOpen {
            showOpenMenus()
            stir()
            if content.state(of: .more)?.availability == .available, let more = circles[.more]?.button,
               more.isEnabled, !more.isHiddenOrHasHiddenAncestor {
                FormKit.window(of: more)?.makeFirstResponder(more)
            }
        }
    }

    /// Queues a pressed tone and starts the task that sends the queue in order, unless one runs.
    private func press(_ tone: DialTone, in room: RoomId) {
        pendingTones.append(tone)
        guard !sendingTones else {
            return
        }
        sendingTones = true
        let actions = actions
        tasks.spawn { [weak self] in
            while let next = self?.nextTone() {
                if await actions.sendTone(next, in: room) == .notSent {
                    self?.toneNotSent()
                }
            }
        }
    }

    /// The call could not take a tone, or its audio did not carry tones it had taken: the person is told, and the tones
    /// pressed after it are dropped too, since without the missing digit they would enter a wrong number.
    private func toneNotSent() {
        pendingTones = []
        showFailure(CallStrings.toneNotSent)
    }

    /// The next queued tone, or none, which ends the sending task.
    private func nextTone() -> DialTone? {
        guard !pendingTones.isEmpty else {
            sendingTones = false
            return nil
        }
        return pendingTones.removeFirst()
    }

    override package func loadView() {
        stage.onLayout = { [weak self] in self?.layoutStage() }
        stage.frame = CGRect(origin: .zero, size: CallWindowLayout.videoSize)
        titleView.onPress = { [weak self] in
            self?.openConversation()
        }
        sizeButton.title = ""
        sizeButton.isBordered = false
        sizeButton.imagePosition = .imageOnly
        sizeButton.target = self
        sizeButton.action = #selector(sizePressed)
        sizeButton.identifier = NSUserInterfaceItemIdentifier("callWindowSize")
        sizeButton.contentTintColor = FabricColor.color(.callSizeGlyph)
        row.identifier = CallRegion.controls
        endedRow.identifier = CallRegion.endedActions
        let press: (CallControl) -> Void = { [weak self] control in self?.perform(control) }
        for control in [CallControl.microphone, .camera, .screenShare, .more] {
            let state = content.state(of: control) ?? CallControlState(control: control, availability: .available, reading: .notAToggle)
            let chevron: String? =
                switch control {
                case .microphone: CallStrings.chooseMicrophone
                case .camera: CallStrings.chooseCamera
                default: nil
                }
            let circle = CallControlCircle(state: state, shape: .large, chevron: chevron, onPress: press)
            circle.onChevron = { [weak self] in self?.showDevices(for: control) }
            circles[control] = circle
            row.addSubview(circle)
        }
        leaveButton.onPress = press
        row.addSubview(leaveButton)
        endedButtons[.close] = CallFlatButton(
            state: CallControlState(control: .close, availability: .available, reading: .notAToggle), look: .translucent, onPress: press)
        endedButtons[.callBack] = CallFlatButton(
            state: CallControlState(control: .callBack, availability: .available, reading: .notAToggle), look: .primary, glyph: .headphones, onPress: press)
        endedButtons.values.forEach(endedRow.addSubview)
        verifyAction.target = self
        verifyAction.action = #selector(verifyIdentity)
        verifyAction.setVoiceOverLabel(verifyAction.title)
        endedRow.addSubview(verifyAction)
        cameraIssue.isHidden = true
        cameraIssue.drawsBackground = true
        cameraIssue.backgroundColor = FabricColor.color(.cardBackground)
        cameraSettings.isHidden = true
        cameraSettings.target = self
        cameraSettings.action = #selector(openCameraSettings)
        cameraSettings.setVoiceOverLabel(cameraSettings.title)
        previewsButton.isHidden = true
        previewsButton.target = self
        previewsButton.action = #selector(togglePreviews)
        for role in [CallParticipantTile.Role.share, .me, .peer] {
            participantTiles[role] = CallParticipantTile(role: role)
        }
        for kind in [CallTile.sharePreview, .selfCamera, .peerCamera] {
            let tile = CallTileView(kind: kind)
            tile.isHidden = true
            tiles[kind] = tile
        }
        // The bands lie under everything: the small window's control band runs under its stage panel.
        [titleBand, controlBand, stageFill, remoteHolder, heldDim].forEach(stage.addSubview)
        participantTiles.values.forEach(stage.addSubview)
        tiles.values.forEach(stage.addSubview)
        captions.wantsLayer = true
        captions.addSubview(statusPill)
        captions.addSubview(titleView)
        [heldLabel, endedAvatar, endedReason, captions, sizeButton, row, endedRow,
         cameraIssue, cameraSettings, previewsButton].forEach(stage.addSubview)
        stage.onPointerMoved = { [weak self] in
            self?.pointerMoved()
        }
        view = stage
        show(content)
    }

    /// Starts quality sampling while the window is on screen.
    override package func viewDidAppear() {
        super.viewDidAppear()
        visibility = .visible
        sampleQuality()
        stir()
    }

    /// Stops quality sampling when the window goes away.
    override package func viewDidDisappear() {
        super.viewDidDisappear()
        visibility = .hidden
        closeKeypad()
        sampleQuality()
    }

    package func apply(_ content: CallWindowContent) {
        if content.facts.session != self.content.facts.session {
            cameraIssue.stringValue = ""
            cameraPermissionRefused = false
            previewsCollapsed = false
        }
        if content.keypadReported != self.content.keypadReported {
            // A newer report of the media than the more menu's own reading.
            checkedKeypad = nil
        }
        let tonesRefused = content.toneRefusals > self.content.toneRefusals
        let leftVideo = self.content.layout == .video && content.layout != .video
        self.content = content
        if leftVideo {
            controlsShown = true
            endFade()
        }
        if tonesRefused {
            // The audio did not carry tones the call had taken (WebRTC refused one or kept one too long).
            toneNotSent()
        }
        if isViewLoaded {
            show(content)
        }
    }

    /// Shows or hides the large window's bands, controls and title (3.25.4's controls hiding): hidden, the stage fills
    /// the window, as Slack never draws an empty band; the small and ended windows' controls never hide.
    package func setControlsShown(_ shown: Bool) {
        endFade()
        controlsShown = shown
        if isViewLoaded {
            show(content)
        }
    }

    /// Switches the window between its large and small size for the rest of the call, as the title's size button does.
    package func toggleSize() {
        chosenSize = windowSize == .large ? .small : .large
        endFade()
        controlsShown = true
        stir()
        if isViewLoaded {
            show(content)
        }
        sizeChanged()
    }

    /// The single-control commands usable from the call panel and from the conversation window.
    package static let shortcutControls: [(ShortcutCommand, CallControl)] = [
        (SearchCallFileShortcuts.toggleMicrophone, .microphone),
        (SearchCallFileShortcuts.toggleCamera, .camera),
        (SearchCallFileShortcuts.toggleScreenShare, .screenShare),
        (SearchCallFileShortcuts.endCall, .hangUp),
        (SearchCallFileShortcuts.callMore, .more),
        (SearchCallFileShortcuts.closeCall, .close),
        (SearchCallFileShortcuts.callBack, .callBack),
    ]

    /// Reads the same availability as the button and presses the same action.
    package func registerShortcut(_ command: ShortcutCommand, control: CallControl, in shortcuts: ShortcutDispatcher) {
        shortcuts.register(
            command, isEnabled: { [weak self] in self?.content.state(of: control)?.isEnabled == true }, repetition: .singlePress,
            perform: { [weak self] in self?.perform(control) })
    }

    /// Registers the panel's controls, including the Slack binding for leaving.
    package func installShortcuts(in shortcuts: ShortcutDispatcher) {
        for (command, control) in Self.shortcutControls {
            registerShortcut(command, control: control, in: shortcuts)
        }
        for (command, control) in SearchCallFileShortcuts.callDeviceChoices {
            shortcuts.register(command, isEnabled: { [weak self] in
                guard let chevron = self?.circles[control]?.chevron else { return false }
                return chevron.isEnabled && !chevron.isHiddenOrHasHiddenAncestor
            }, repetition: .singlePress, perform: { [weak self] in self?.showDevices(for: control) })
        }
        registerShortcut(SearchCallFileShortcuts.toggleCall, control: .hangUp, in: shortcuts)
        shortcuts.register(
            SearchCallFileShortcuts.callKeypad, isEnabled: { [weak self] in self?.offersKeypad == true },
            perform: { [weak self] in self?.showKeypad() })
        shortcuts.register(SearchCallFileShortcuts.closeKeypad, isEnabled: { [weak self] in self?.keypad != nil },
                           perform: { [weak self] in self?.closeKeypad() })
        shortcuts.register(SearchCallFileShortcuts.toggleHold, isEnabled: { [weak self] in self?.content.holdItem?.enabled == true },
                           repetition: .singlePress, perform: { [weak self] in self?.holdChosen(nil) })
        shortcuts.register(SearchCallFileShortcuts.showCallConversation, isEnabled: { true },
                           perform: { [weak self] in
            guard let self else { return }
            showConversation(content.facts.room)
        })
        shortcuts.register(SearchCallFileShortcuts.resizeCallWindow, isEnabled: { [weak self] in self.map { $0.content.layout != .ended } ?? false },
                           perform: { [weak self] in self?.toggleSize() })
        for (command, tone) in SearchCallFileShortcuts.callTones {
            shortcuts.register(command, isInScope: { [weak self] in self?.keypad != nil },
                               isEnabled: { [weak self] in self?.offersKeypad == true }, repetition: .singlePress, perform: { [weak self] in
                guard let self else { return }
                press(tone, in: content.facts.room)
            })
        }
    }

    /// Asks for what a press of `control` means in the current content.
    package func perform(_ control: CallControl) {
        let facts = content.facts
        let room = facts.room
        let actions = actions
        switch control {
        case .microphone:
            toggleMute(.microphone, drawn: facts.microphone, in: room)
        case .camera:
            if facts.streams.cameraTrack {
                toggleMute(.camera, drawn: facts.camera, in: room)
            } else {
                tasks.spawn { [weak self] in
                    let outcome = await actions.turnOnCamera(in: room)
                    self?.cameraEnded(outcome)
                }
            }
        case .screenShare:
            guard shareProgress == nil else {
                return
            }
            let sharing = facts.streams.sharing
            shareProgress = sharing ? .stopping : .starting
            show(content)
            tasks.spawn { [weak self] in
                let outcome = await actions.setSharing(!sharing, in: room)
                self?.shareEnded(outcome)
            }
        case .hangUp:
            tasks.spawn { await actions.hangUp(in: room) }
        case .answer:
            let call = CallKey(room: room, call: facts.call)
            tasks.spawn { await actions.answer(call, withCamera: false) }
        case .decline:
            tasks.spawn { await actions.decline(in: room) }
        case .more:
            openMore()
        case .close:
            closeWindow()
        case .callBack:
            guard !placingCallBack, content.state(of: .callBack)?.isEnabled == true else {
                return
            }
            placingCallBack = true
            if isViewLoaded {
                show(content)
            }
            tasks.spawn { [weak self] in
                let outcome = await actions.callBack(in: room)
                self?.callBackEnded(outcome)
            }
        }
    }

    /// Toggles `track` from the state its control shows: the one an earlier press asked for while that press's request is
    /// under way, else `drawn`, the content's. The control reads the new state at once; once the latest press's request
    /// ended, it reads the content again.
    private func toggleMute(_ track: LocalTrackKind, drawn: MuteState, in room: RoomId) {
        let next: MuteState = (requestedMute[track] ?? drawn) == .muted ? .unmuted : .muted
        requestedMute[track] = next
        let press = mutePresses[track, default: 0] + 1
        mutePresses[track] = press
        if isViewLoaded {
            show(content)
        }
        let actions = actions
        tasks.spawn { [weak self] in
            await actions.setMute(track, next, in: room)
            guard let self, self.mutePresses[track] == press else {
                return
            }
            self.requestedMute[track] = nil
            if self.isViewLoaded {
                self.show(self.content)
            }
        }
    }

    /// A toggle of the microphone or the camera as drawn: reading the state a press asked for while its request is under
    /// way (`toggleMute`).
    private func requestedState(_ state: CallControlState) -> CallControlState {
        let track: LocalTrackKind
        switch state.control {
        case .microphone: track = .microphone
        case .camera: track = .camera
        default: return state
        }
        guard let requested = requestedMute[track], state.reading != .notAToggle else {
            return state
        }
        return CallControlState(control: state.control, availability: state.availability, reading: ToggleReading(requested))
    }

    /// The microphone's or the camera's chevron: that device's menu.
    private func showDevices(for control: CallControl) {
        guard let anchor = circles[control]?.chevron else {
            return
        }
        present(control == .microphone ? deviceMenu.makeMicrophoneMenu() : deviceMenu.makeMenu(), below: anchor, for: control)
    }

    /// Holds the More anchor while the capability read runs, then opens the current call's menu.
    private func openMore() {
        guard !openMenus.contains(.more), content.state(of: .more)?.isEnabled == true else { return }
        let facts = content.facts
        let actions = actions
        openMenus.insert(.more)
        if !controlsShown || chromeFade?.showing == false {
            setControlsShown(true)
        }
        showOpenMenus()
        tasks.spawn { [weak self] in
            let keypad = await actions.recheckKeypad(in: facts.room)
            guard let self else { return }
            guard self.content.facts.call == facts.call, self.content.state(of: .more)?.isEnabled == true,
                  let anchor = self.circles[.more]?.button else {
                self.menuClosed(for: .more)
                return
            }
            self.present(self.makeMoreMenu(keypad: keypad), below: anchor, for: .more)
        }
    }

    /// Opens `menu` below `anchor` for `control`, which shows it open until it closes; the controls stay meanwhile.
    private func present(_ menu: NSMenu, below anchor: NSView, for control: CallControl) {
        openMenus.insert(control)
        showOpenMenus()
        menus.show(menu, below: anchor) { [weak self] in
            self?.menuClosed(for: control)
        }
    }

    /// The menu of `control` closed: the control no longer shows it open, and the controls' 3 s start again.
    private func menuClosed(for control: CallControl) {
        openMenus.remove(control)
        showOpenMenus()
        stir()
    }

    /// More shows its open look while its menu or the keypad below it is open, a chevron while its device menu is.
    private func showOpenMenus() {
        circles[.more]?.setOpen(openMenus.contains(.more) || keypad != nil, .main)
        circles[.microphone]?.setOpen(openMenus.contains(.microphone), .chevron)
        circles[.camera]?.setOpen(openMenus.contains(.camera), .chevron)
    }

    /// Whether the large window's controls stay whatever the pointer does: a menu or the keypad is open, or VoiceOver
    /// or Full Keyboard Access runs (3.25.4).
    package var controlsHeld: Bool {
        !openMenus.isEmpty || keypad != nil || assistiveTechnologyRuns()
    }

    /// The pointer moved over the window: hidden controls come back, and their 3 s start again. While the controls
    /// show, this only notes the time: nothing is laid out or drawn.
    package func pointerMoved() {
        if !controlsShown || chromeFade?.showing == false {
            fadeIn()
        }
        stir()
    }

    /// Starts the controls' 3 s again from now, and the task that waits for them unless one waits already; without a
    /// clock the controls stay.
    private func stir() {
        guard windowSize == .large, content.layout == .video, let clock, let activity else {
            return
        }
        lastStir = clock.now
        guard !waitingToHide else {
            return
        }
        waitingToHide = true
        tasks.spawn(tracked: activity, "calls.controlsHide") { [weak self] in
            while let due = self?.hideDue, clock.now < due {
                do {
                    try await clock.sleep(until: due)
                } catch {
                    return
                }
            }
            self?.stillEnded()
        }
    }

    /// When the controls hide unless something stirs them first.
    private var hideDue: ClockReading? {
        lastStir?.advanced(by: Self.controlsHide)
    }

    /// The pointer stayed still for `controlsHide`: the large window's controls hide unless they are held.
    private func stillEnded() {
        waitingToHide = false
        guard CallWindowMetrics.hidesIdleChrome(isExpanded: windowSize == .large, displaysVideo: content.layout == .video),
            controlsShown, chromeFade == nil, !controlsHeld, failureText == nil
        else {
            return
        }
        fadeOut()
    }

    /// The views of the large window's chrome that fade together.
    private var fadingChrome: [NSView] {
        [controlBand, sizeButton, statusPill, row, titleView, titleBand]
    }

    /// The controls start to hide: they fade out over `standard` and then hide (3.25.4). They take no click from the
    /// moment the fade starts. With Reduce Motion, or without a clock, they hide at once.
    private func fadeOut() {
        guard let clock, let activity, displayOptions().motion != .reduced else {
            setControlsShown(false)
            return
        }
        stage.refusingClicks = fadingChrome
        run(ChromeFade(showing: false, start: clock.now, from: chromeOpacity, number: nextFade()), on: clock, activity)
    }

    /// The controls come back: shown and clickable at once, fading in over `quick` from what is drawn now, from nothing
    /// when they were hidden and from the fade-out's opacity when one was under way. With Reduce Motion, or without a
    /// clock, they show at once.
    private func fadeIn() {
        guard let clock, let activity, displayOptions().motion != .reduced else {
            setControlsShown(true)
            return
        }
        let from: CGFloat = controlsShown ? chromeOpacity : 0
        stage.refusingClicks = []
        if !controlsShown {
            setChromeOpacity(from)
            controlsShown = true
            if isViewLoaded {
                show(content)
            }
        }
        run(ChromeFade(showing: true, start: clock.now, from: from, number: nextFade()), on: clock, activity)
    }

    /// A number for the next fade, which replaces any under way.
    private func nextFade() -> Int {
        fadeCount += 1
        return fadeCount
    }

    /// Runs `fade` frame by frame on `clock`: each frame sets the chrome's opacity and nothing else, so a fade lays
    /// nothing out and redraws nothing; the frames end with the fade, or when another fade or a change of the controls
    /// replaces it.
    private func run(_ fade: ChromeFade, on clock: OpenedClock, _ activity: Activity) {
        chromeFade = fade
        tasks.spawn(tracked: activity, "calls.chromeFade") { [weak self] in
            var frame = 1
            while self?.step(fade, at: clock.now) == false {
                let due = min(fade.start.advanced(by: Self.fadeFrame * frame), fade.start.advanced(by: fade.length))
                frame += 1
                do {
                    try await clock.sleep(until: due)
                } catch {
                    return
                }
            }
        }
    }

    /// Draws `fade` at `now`; true when it is over or was replaced. A fade-out that ends hides the controls.
    private func step(_ fade: ChromeFade, at now: ClockReading) -> Bool {
        guard chromeFade?.number == fade.number else {
            return true
        }
        let progress = fade.progress(at: now)
        setChromeOpacity(fade.opacity(at: progress))
        guard progress >= 1 else {
            return false
        }
        chromeFade = nil
        if !fade.showing {
            setControlsShown(false)
        }
        return true
    }

    /// Ends any fade: the chrome is drawn whole and takes clicks.
    private func endFade() {
        chromeFade = nil
        stage.refusingClicks = []
        setChromeOpacity(1)
    }

    /// Draws the chrome at `opacity`: the layers' opacity only, with no implicit animation.
    private func setChromeOpacity(_ opacity: CGFloat) {
        guard opacity != chromeOpacity || fadingChrome.contains(where: { $0.alphaValue != opacity }) else {
            return
        }
        chromeOpacity = opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for view in [controlBand, sizeButton, statusPill, row, titleView, titleBand] {
            view.alphaValue = fadingChrome.contains(view) ? opacity : CallVisualMetrics.fullyVisibleOpacity
        }
        CATransaction.commit()
    }

    /// The share the screen share control asked for ended: the control is enabled again, and a refusal by the system's
    /// privacy setting shows the System Settings alert, any other failure "Couldn't share your screen" (3.25.6).
    private func shareEnded(_ outcome: ShareChange) {
        shareProgress = nil
        switch outcome {
        case .done, .cancelled: break
        case .refusedAccess: alerts.screenAccessRefused(on: FormKit.window(of: stage))
        case .failed: showFailure(CallStrings.shareFailed)
        }
        show(content)
    }

    /// Shows the failure beside the call controls and keeps the caller's title visible. Each failure is announced once.
    package func showFailure(_ text: String, afterTheEnd: Bool = false) {
        failureCount += 1
        let count = failureCount
        failureText = text
        failureAfterTheEnd = afterTheEnd
        if content.layout != .ended {
            endFade()
            controlsShown = true
        }
        if isViewLoaded {
            captions.crossfadeCaption(duration: MotionToken.quick.seconds)
            show(content)
            poster.announce(text, priority: .medium, from: stage)
        }
        guard let clock, let activity else {
            return
        }
        let until = clock.now.advanced(by: Self.failureShown)
        tasks.spawn(tracked: activity, "calls.failureText") { [weak self] in
            do {
                try await clock.sleep(until: until)
            } catch {
                return
            }
            self?.failureEnded(count)
        }
    }

    /// Returns once every press the window started has returned and the window answered it, so a test reads the window
    /// after a press without a clock.
    package func pressesSettled() async {
        await tasks.settled()
    }

    /// How long a failure text shows.
    package static let failureShown = Duration.seconds(3)

    /// Call Back in the ended window ended: a refusal shows its words in the ended window's title for 3 s, the one failure
    /// an ended window shows, since the press was made there after the end (3.25.5).
    private func callBackEnded(_ outcome: CallBackOutcome) {
        placingCallBack = false
        switch outcome {
        case .placed:
            if isViewLoaded {
                show(content)
            }
        case .refused(let refusal):
            showFailure(refusal.text, afterTheEnd: true)
        }
    }

    /// The 3 s of failure `count` ended: the text goes unless a newer failure replaced it.
    private func failureEnded(_ count: Int) {
        guard count == failureCount else {
            return
        }
        failureText = nil
        failureAfterTheEnd = false
        stir()
        if isViewLoaded {
            captions.crossfadeCaption(duration: MotionToken.quick.seconds)
            show(content)
        }
    }

    /// The title's press: the call's conversation in the main window.
    private func openConversation() {
        showConversation(content.facts.room)
    }

    /// The size button's press.
    @objc private func sizePressed() {
        toggleSize()
    }

    /// The more menu's Show Keypad.
    @objc private func keypadChosen(_ sender: Any?) {
        showKeypad()
    }

    /// The more menu's hold item: holds or resumes the call, and says so when the other side's answer did not come or the
    /// call no longer offered the change (3.25.8): a hold that did not work left the call as it was, so the other side
    /// hears this side again, and the window must not leave the person believing otherwise.
    @objc private func holdChosen(_ sender: Any?) {
        guard let hold = content.holdItem else {
            return
        }
        let room = content.facts.room
        let actions = actions
        let holding = !hold.resumes
        tasks.spawn { [weak self] in
            let outcome = await actions.setHold(holding, in: room)
            self?.holdEnded(outcome, holding: holding)
        }
    }

    /// The hold or resume the more menu asked for ended: anything but a change the other side answered, or a call that
    /// ended first (the ended window says why), shows "Couldn't put the call on hold" or "Couldn't resume the call".
    private func holdEnded(_ outcome: MediaChangeOutcome, holding: Bool) {
        switch outcome {
        case .changed, .failed(.callEnded):
            return
        case .unavailable, .failed(.negotiationFailed), .failed(.capture):
            showFailure(holding ? CallStrings.holdFailed : CallStrings.resumeFailed)
        }
    }

    @objc private func openCameraSettings() {
        openCameraPrivacy?()
    }

    @objc private func togglePreviews() {
        previewsCollapsed.toggle()
        showStage(content, name: name)
        stage.needsLayout = true
    }

    @objc private func verifyIdentity() {
        guard content.statusLine == .ended(.identityUnconfirmed), case .user(let user) = content.facts.counterpart else { return }
        verifyPeer?(user, name.revealForDisplay(), content.facts.room)
    }

    /// Explains the camera failure and confirms audio when the call is still connected and off hold.
    private func cameraEnded(_ outcome: MediaChangeOutcome) {
        let audioContinues = if case .connected = content.facts.stage {
            content.facts.streams.hold == .none && content.facts.streams.holdChange == nil
        } else {
            false
        }
        switch outcome {
        case .changed, .failed(.callEnded):
            cameraIssue.stringValue = ""
            cameraPermissionRefused = false
        case .failed(.capture(.permissionDenied(.camera))):
            cameraPermissionRefused = true
            cameraIssue.stringValue = CallStrings.cameraRefused(audioContinues: audioContinues)
        case .unavailable, .failed(.negotiationFailed), .failed(.capture):
            cameraPermissionRefused = false
            cameraIssue.stringValue = CallStrings.cameraFailed(audioContinues: audioContinues)
        }
        if isViewLoaded {
            show(content)
            if !cameraIssue.stringValue.isEmpty {
                poster.announce(cameraIssue.stringValue, priority: .medium, from: stage)
            }
        }
    }

    /// The screen share control as the content draws it, disabled with its action's text while a share it started or
    /// stopped is under way; a stop already reads off, since the share ended on this Mac at once (3.25.6).
    private func sharingState(_ state: CallControlState) -> CallControlState {
        switch shareProgress {
        case .none: state
        case .starting: CallControlState(control: .screenShare, availability: .unavailable(.startingShare), reading: state.reading)
        case .stopping: CallControlState(control: .screenShare, availability: .unavailable(.stoppingShare), reading: .off)
        }
    }

    /// The peer's name.
    private var name: UserText {
        labels.name(of: content.facts.counterpart, in: content.facts.room)
    }

    /// The peer's avatar.
    private var face: AvatarContent {
        labels.avatar(of: content.facts.counterpart, in: content.facts.room)
    }

    /// Whether the large window shows the peer's shared screen across its stage.
    private var showsScreen: Bool {
        windowSize == .large && content.layout == .video && content.stage == .screen
    }

    /// The mini window keeps names and the microphone indicator below each picture.
    private var showsCompactIdentities: Bool {
        windowSize == .small && content.layout != .ended
    }

    /// Shows the content: the bands, the words, the controls and the pictures.
    private func show(_ content: CallWindowContent) {
        if !offersKeypad, keypad != nil {
            closeKeypad()
        }
        let name = name
        let ended = content.layout == .ended
        let large = windowSize == .large
        let chrome = !large || controlsShown
        stage.setAccessibilityLabel(CallStrings.windowTitle(with: name))
        let failure = ended && !failureAfterTheEnd ? nil : failureText
        let titleFailure = ended ? failure : nil
        let words =
            if let titleFailure {
                titleFailure
            } else if content.nameCapsule == .peerSharing {
                content.nameCapsule.text(name: name)
            } else {
                CallStrings.windowTitle(with: name)
            }
        titleView.size = large ? CallVisualMetrics.titleLarge : CallVisualMetrics.titleSmall
        titleView.show(words)
        titleView.isHidden = !(chrome || titleFailure != nil)
        // The small window draws Slack's mini gradients too: its title band, and the control band under its stage panel.
        titleBand.isHidden = large ? titleView.isHidden : false
        controlBand.isHidden = large ? !chrome || ended : false
        sizeButton.isHidden = ended || !chrome
        // Slack's size glyph is a rounded rectangle with two filled wedges in a dim lilac grey, pointing in to the centre
        // in the large window (20 x 17.5 pt, `huddles/013`) and out to the corners in the mini window (17 x 15 pt,
        // `huddles/037`).
        let sizeLabel = large ? CallStrings.showSmallWindow : CallStrings.showLargeWindow
        sizeButton.image = CallGlyph.size(large ? .collapse : .expand, label: sizeLabel)
        sizeButton.contentTintColor = FabricColor.color(.callSizeGlyph)
        sizeButton.toolTip = sizeLabel
        sizeButton.setVoiceOverLabel(sizeLabel)
        for control in [CallControl.microphone, .camera, .screenShare, .more] {
            guard let circle = circles[control] else {
                continue
            }
            let state = control == .screenShare ? content.state(of: control).map(sharingState) : content.state(of: control).map(requestedState)
            if let state {
                circle.apply(state)
            }
            circle.resize(large ? .large : .small)
            circle.isHidden = state == nil
        }
        leaveButton.isHidden = content.state(of: .hangUp) == nil
        row.identifier = large ? CallRegion.controls : CallRegion.audioControls
        row.isHidden = ended || !chrome
        for control in [CallControl.close, .callBack] {
            guard let button = endedButtons[control] else {
                continue
            }
            let state = content.endedActions.first { $0.control == control }
            if let state {
                button.apply(control == .callBack && placingCallBack
                    ? CallControlState(control: control, availability: .unavailable(.placingCallBack), reading: state.reading)
                    : state)
            }
            button.isHidden = state == nil
        }
        endedRow.isHidden = !ended
        let knownPeer = if case .user = content.facts.counterpart { true } else { false }
        verifyAction.isHidden = content.statusLine != .ended(.identityUnconfirmed) || verifyPeer == nil || !knownPeer
        cameraIssue.isHidden = ended || cameraIssue.stringValue.isEmpty
        cameraSettings.isHidden = cameraIssue.isHidden || !cameraPermissionRefused || openCameraPrivacy == nil
        endedAvatar.isHidden = !ended
        endedReason.isHidden = !ended
        endedAvatar.show(face)
        endedReason.stringValue = ended ? content.statusLine.text(name: name) : ""
        let status = ended ? nil : failure
        var line = content.statusLine.text(name: name)
        // The mini window omits the local sharing tile. Keep its disclosure next
        // to the timer instead, including when the camera is on as well.
        if !large, !ended, content.facts.streams.sharing {
            let sharing = content.held == .local ? CallStrings.sharingPaused : CallStrings.sharingScreen
            line = sharing + " · " + line
        }
        statusPill.show(status ?? line)
        statusPill.isHidden = status == nil && (ended || !chrome || (large && content.held != nil))
        attachPictures(content)
        showStage(content, name: name)
        stage.showMiniPanel(!large)
        stage.needsLayout = true
        sampleQuality()
    }

    /// Shows the stage: the tiles side by side with their pictures, names and badges, or the peer's shared screen with
    /// the small tiles, and the held label.
    private func showStage(_ content: CallWindowContent, name: UserText) {
        let ended = content.layout == .ended
        let screen = showsScreen
        // A voice call can acquire a camera without changing media sessions.
        // Resolve the preview when video becomes available, and drop it on mute.
        if !content.tiles.contains(.selfCamera) {
            localPreview = nil
        } else if localPreview == nil, let session = content.facts.session {
            localPreview = surfaces.localPreview(for: session)
        }
        let roles = gridRoles(content)
        let shareInStrip = screen && !previewsCollapsed && content.tiles.contains(.sharePreview)
        if content.held != nil || shareProgress == .stopping || (!shareInStrip && !roles.contains(.share)) {
            screenPreview = nil
        } else if screenPreview == nil, let session = content.facts.session {
            screenPreview = surfaces.screenPreview(for: session)
        }
        if !roles.contains(.share) { participantTiles[.share]?.show(layer: nil) }
        tiles[.sharePreview]?.show(layer: shareInStrip ? screenPreview : nil)
        let held = content.held.map { $0.text(name: name) }
        remoteHolder.isHidden = !screen
        if screen {
            place(remoteScreen, in: remoteHolder)
            remoteScreen?.isHidden = false
            remoteHolder.setAccessibilityLabel(CallStrings.peerScreen(name))
        } else {
            remoteHolder.setAccessibilityLabel(nil)
        }
        previewsButton.isHidden = !screen || content.tiles.isEmpty
        previewsButton.title = previewsCollapsed ? "Show Participants" : "Hide Participants"
        previewsButton.setVoiceOverLabel(previewsButton.title)
        for (kind, tile) in tiles {
            tile.isHidden = !(screen && !previewsCollapsed && content.tiles.contains(kind))
            tile.alphaValue = held == nil ? 1 : 0.5
        }
        if screen {
            participantTiles[.me]?.show(layer: nil)
            tiles[.peerCamera]?.show(content.tiles.contains(.peerCamera) ? remoteCamera : nil)
            remoteCamera?.isHidden = false
            tiles[.peerCamera]?.setAccessibilityLabel(CallStrings.peerCamera(name))
            tiles[.selfCamera]?.show(layer: localPreview)
        } else {
            tiles[.selfCamera]?.show(layer: nil)
        }
        for (role, tile) in participantTiles {
            tile.isHidden = !roles.contains(role)
            tile.alphaValue = held == nil || role == .share ? 1 : 0.5
            tile.compactIdentity = showsCompactIdentities
        }
        if let me = participantTiles[.me], roles.contains(.me) {
            let ownName = showsCompactIdentities ? CallStrings.you : labels.ownName()?.revealForDisplay() ?? CallStrings.you
            me.show(name: ownName, face: labels.ownAvatar(), muted: content.facts.microphone == .muted, invited: false)
            me.show(layer: localPreview)
            me.setAccessibilityLabel(CallStrings.yourCamera)
        }
        if let peer = participantTiles[.peer], roles.contains(.peer) {
            let invited: Bool =
                switch content.facts.stage {
                case .preparing, .calling: true
                case .incoming, .answering, .connecting, .connected, .reconnecting, .ended: false
                }
            peer.show(name: name.revealForDisplay(), face: face, muted: false, invited: invited)
            let picture: NSView? =
                switch content.stage {
                case .camera: remoteCamera
                case .screen: remoteScreen
                case .cameraOff, .waiting: nil
                }
            picture?.isHidden = false
            peer.show(picture: picture)
            peer.setAccessibilityLabel(picture == nil ? CallStrings.peerCameraOff(name) : CallStrings.peerCamera(name))
        }
        if let share = participantTiles[.share], roles.contains(.share) {
            let caption = content.held == .local ? CallStrings.sharingPaused : CallStrings.sharingScreen
            share.show(name: caption, muted: false, invited: false)
            share.show(layer: screenPreview)
            share.setAccessibilityLabel(caption)
        }
        // The mini window has the hold text in its status pill.
        stage.showHold(held, showLabel: !ended && windowSize != .small, overScreen: screen)
    }

    /// The tiles side by side on the stage: none while the large window shows the peer's screen or the call has ended;
    /// this side's share while it shares, in the large window; then this side and the peer.
    private func gridRoles(_ content: CallWindowContent) -> [CallParticipantTile.Role] {
        if content.layout == .ended || showsScreen {
            return []
        }
        let share = windowSize == .large && content.layout == .video && content.facts.streams.sharing
        return (share ? [.share] : []) + [.me, .peer]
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

    /// Lays the window out for the content's size and the view's size.
    private func layoutStage() {
        let size = stage.bounds.size
        let window = windowSize
        let large = window == .large
        let controls = [CallControl.microphone, .camera, .screenShare, .more]
        let slots = controls.filter { content.state(of: $0) != nil || (window == .small && $0 == .camera) }
        let arrangedCircles = slots.compactMap { circles[$0] }
        let leaveWidth = max(leaveButton.fittingWidth, CallVisualMetrics.minimumActionWidth)
        let layout = CallWindowLayout(
            size: size, window: window, controls: arrangedCircles.map(\.width), leave: leaveWidth, titleCentre: titleCentre,
            bands: !large || controlsShown)
        stageFrame = layout.stage
        for (circle, frame) in zip(arrangedCircles, layout.controls) {
            circle.frame = frame
        }
        row.frame = stage.bounds
        leaveButton.frame = layout.leave
        captions.frame = stage.bounds
        titleBand.frame = layout.titleBand
        controlBand.frame = layout.controlBand
        let titleWidth = min(titleView.fittingWidth, max(0, size.width - CallVisualMetrics.titleControlClearance))
        let titleHeight = CallVisualMetrics.titleHeight
        // The small window's capitals sit 1.5 pt above the traffic lights' line, as Slack's mini title (`huddles/031`, cap
        // top 9.5 pt); the large window's centre on its band.
        let titleY = layout.titleCentreY - titleHeight / 2 + (large ? 0 : CallVisualMetrics.miniTitleLift)
        titleView.frame = CGRect(x: ((size.width - titleWidth) / 2).rounded(), y: (titleY * 2).rounded() / 2, width: titleWidth, height: titleHeight)
        let sizeCentre = large ? CallVisualMetrics.largeSizeCentre : CallVisualMetrics.smallSizeCentre
        sizeButton.frame = CGRect(
            x: size.width - sizeCentre - CallVisualMetrics.sizeButtonSide / 2, y: (layout.titleCentreY - CallVisualMetrics.sizeButtonSide / 2 + (large ? 0 : CallVisualMetrics.miniSizeLift)).rounded(), width: CallVisualMetrics.sizeButtonSide,
            height: CallVisualMetrics.sizeButtonSide)
        stageFill.frame = layout.stage
        let previews = showsScreen && !previewsCollapsed ? content.tiles : []
        let previewHeight = previews.isEmpty ? 0 : min(CallWindowLayout.tileSize.height, layout.stage.height / 4)
        let disclosureSize = previewsButton.isHidden ? CGSize.zero : previewsButton.intrinsicContentSize
        let disclosureHeight = disclosureSize.height == 0 ? 0 : disclosureSize.height + 8
        let stripHeight = max(previewHeight, disclosureHeight)
        let cameraHeight: CGFloat = cameraIssue.isHidden ? 0 : 44
        let statusHeight = !showsScreen || statusPill.isHidden ? 0 : CallStatusPill.height + 2 * CallWindowLayout.statusInset
        remoteHolder.frame = CGRect(
            x: layout.stage.minX, y: layout.stage.minY + stripHeight + cameraHeight, width: layout.stage.width,
            height: max(0, layout.stage.height - stripHeight - statusHeight - cameraHeight))
        heldDim.frame = layout.stage
        let statusWidth = statusPill.fittingWidth(limit: max(0, layout.stage.width - 2 * CallWindowLayout.statusInset))
        statusPill.frame = CGRect(
            x: layout.stage.minX + CallWindowLayout.statusInset, y: layout.stage.maxY - CallWindowLayout.statusInset - CallStatusPill.height,
            width: statusWidth, height: CallStatusPill.height)
        let roles = gridRoles(content)
        let cameraArea = CGRect(x: layout.stage.minX, y: layout.stage.minY + cameraHeight, width: layout.stage.width,
                                height: max(0, layout.stage.height - cameraHeight))
        let nameWidth = showsCompactIdentities ? roles.compactMap { participantTiles[$0]?.pillWords.fittingSize.width }.max() : nil
        let frames = CallWindowLayout.tiles(count: roles.count, in: cameraArea, window: window, compactNameWidth: nameWidth)
        for (role, frame) in zip(roles, frames) {
            participantTiles[role]?.frame = frame
        }
        if showsScreen {
            let spacing: CGFloat = 8
            let strip = CGRect(x: layout.stage.minX, y: layout.stage.minY, width: max(0, layout.stage.width - disclosureSize.width - 2 * spacing),
                               height: previewHeight)
            previewsButton.frame = CGRect(x: layout.stage.maxX - disclosureSize.width - spacing,
                                          y: layout.stage.minY + (stripHeight - disclosureSize.height) / 2,
                                          width: disclosureSize.width, height: disclosureSize.height)
            let frames = CallWindowLayout.tiles(count: previews.count, in: strip, window: .small)
            for (tile, frame) in zip(previews, frames) { tiles[tile]?.frame = frame.intersection(strip) }
        } else {
            let stacked = content.tiles.filter { $0 != .peerCamera }
            for (tile, frame) in zip(stacked, CallWindowLayout.stackedTiles(count: stacked.count, in: layout.stage)) {
                tiles[tile]?.frame = frame
            }
        }
        let peer = roles.contains(.peer) ? participantTiles[.peer] : nil
        let heldArea = Self.heldArea(peerTile: peer?.frame, stage: layout.stage)
        var labelFrame = stage.heldLabelFrame(in: heldArea)
        if let peer {
            let overPortrait = !heldLabel.isHidden && content.stage == .cameraOff
            peer.heldCaptionHeight = overPortrait ? labelFrame.height : 0
            if overPortrait {
                labelFrame.origin.y = peer.frame.minY + peer.heldCaptionTop - labelFrame.height
            }
        }
        heldLabel.frame = labelFrame
        if !cameraIssue.isHidden {
            let inset: CGFloat = 12
            let width = cameraSettings.isHidden ? 0 : cameraSettings.intrinsicContentSize.width
            let y = layout.stage.minY + stripHeight
            cameraIssue.frame = CGRect(x: layout.stage.minX + inset, y: y, width: max(0, layout.stage.width - width - 3 * inset), height: cameraHeight)
            cameraSettings.frame = CGRect(x: layout.stage.maxX - inset - width, y: y + inset / 2, width: width,
                                          height: cameraSettings.intrinsicContentSize.height)
        }
        layoutEnded(size: size, stage: layout.stage)
    }

    /// The ended window: the peer's avatar and the reason centred on the stage, Close and Call Back on the row's line.
    private func layoutEnded(size: CGSize, stage area: CGRect) {
        stage.placeEndedContent(avatar: endedAvatar, in: area, width: size.width)
        endedRow.frame = stage.bounds
        let shown: [NSButton] = [CallControl.close, .callBack].compactMap { control in
            endedButtons[control].flatMap { $0.isHidden ? nil : $0 }
        } + (verifyAction.isHidden ? [] : [verifyAction])
        let widths = shown.map { button in
            let width = (button as? CallFlatButton)?.fittingWidth ?? button.intrinsicContentSize.width
            return max(width, CallVisualMetrics.minimumActionWidth)
        }
        for (button, frame) in zip(shown, CallWindowLayout.endedActions(widths: widths, size: size)) {
            button.frame = frame
        }
    }

    /// The remote renderers stay attached for the lifetime of the media session.
    private func attachPictures(_ content: CallWindowContent) {
        guard attached != content.facts.session else {
            return
        }
        attached = content.facts.session
        for tile in participantTiles.values {
            tile.show(picture: nil)
            tile.show(layer: nil)
        }
        tiles.values.forEach {
            $0.show(nil)
            $0.show(layer: nil)
        }
        remoteCamera?.removeFromSuperview()
        remoteScreen?.removeFromSuperview()
        remoteCamera = nil
        remoteScreen = nil
        localPreview = nil
        screenPreview = nil
        guard let session = content.facts.session else {
            return
        }
        remoteCamera = surfaces.remoteVideo(for: session)
        remoteScreen = surfaces.remoteScreen(for: session)
        for remote in [remoteCamera, remoteScreen].compactMap(\.self) {
            remote.setAccessibilityElement(false)
        }
    }

    /// Tells the engine whether the window can be seen.
    private func sampleQuality() {
        guard let session = content.facts.session else {
            return
        }
        surfaces.setQualitySampling(visibility, for: session)
    }

}

/// A share the call window's screen share control is waiting for (DESIGN.md 3.25.5, 3.25.6).
nonisolated package enum ShareProgress: Sendable, Equatable {
    /// The picker shows or the share is being added: "Starting screen sharing…".
    case starting
    /// The share stopped on this Mac and is being removed from the call: "Stopping screen sharing…".
    case stopping
}

/// The keypad's popover closing on its own (Escape, a click outside) forgets the keypad.
extension CallViewController: NSPopoverDelegate {
    /// The keypad's popover closed: the keypad is forgotten, and Show Keypad opens a new one.
    package func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover, popover === keypadPopover else {
            return
        }
        forgetKeypad()
    }
}

/// A fade of the call window's chrome (DESIGN.md 3.25.4): out over `standard` (0.25 s) as the controls hide, in over
/// `quick` (0.15 s) as the pointer brings them back, both eased out (2.10).
struct ChromeFade: Equatable {
    let showing: Bool
    /// When the fade started.
    let start: ClockReading
    /// The opacity it started from.
    let from: CGFloat
    /// Which fade it is.
    let number: Int

    /// How long the fade lasts.
    var length: Duration {
        showing ? MotionToken.quick.duration : MotionToken.standard.duration
    }

    /// How far the fade has gone at `now`, from 0 to 1.
    func progress(at now: ClockReading) -> Double {
        min(1, max(0, (now.sinceOrigin - start.sinceOrigin) / length))
    }

    /// The opacity at `progress`, eased out from `from` to fully shown or hidden.
    func opacity(at progress: Double) -> CGFloat {
        let target: CGFloat = showing ? 1 : 0
        return from + (target - from) * CGFloat(Self.easeOut(progress))
    }

    /// The ease-out curve of the motion tokens, CSS's and Core Animation's `easeOut` (the cubic Bézier 0, 0, 0.58, 1):
    /// the value at time `x`, found by bisection on the curve's x.
    static func easeOut(_ x: Double) -> Double {
        guard x > 0 else {
            return 0
        }
        guard x < 1 else {
            return 1
        }
        func bezier(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
            3 * (1 - t) * (1 - t) * t * p1 + 3 * (1 - t) * t * t * p2 + t * t * t
        }
        var low = 0.0
        var high = 1.0
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if bezier(mid, 0, 0.58) < x {
                low = mid
            } else {
                high = mid
            }
        }
        return bezier((low + high) / 2, 0, 1)
    }
}

/// The assistive technologies that reach the call window's controls without moving the pointer, as the system reports
/// them; while any runs, the large window's controls do not hide (3.25.4). Voice Control sets no flag an app can read,
/// so it is not among them.
nonisolated package struct AssistiveTechnology: Sendable, Equatable {
    package let voiceOver: Bool
    /// Full Keyboard Access.
    package let fullKeyboardAccess: Bool
    package let switchControl: Bool

    /// The technologies from their flags.
    package init(voiceOver: Bool, fullKeyboardAccess: Bool, switchControl: Bool) {
        self.voiceOver = voiceOver
        self.fullKeyboardAccess = fullKeyboardAccess
        self.switchControl = switchControl
    }

    /// What the system reports now.
    @MainActor
    package static var current: AssistiveTechnology {
        AssistiveTechnology(
            voiceOver: NSWorkspace.shared.isVoiceOverEnabled, fullKeyboardAccess: NSApplication.shared.isFullKeyboardAccessEnabled,
            switchControl: NSWorkspace.shared.isSwitchControlEnabled)
    }

    /// Whether the controls stay: any of the three runs.
    package var holdsControls: Bool {
        voiceOver || fullKeyboardAccess || switchControl
    }
}
