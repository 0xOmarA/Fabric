package import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricVoIP
internal import QuartzCore

/// The content of the call window (ES 1.6.7): the remote picture, the local preview, the status and the labelled
/// control bar.
///
/// The controller applies `CallWindowContent` values and nothing else: it keeps its buttons, changes their label,
/// symbol and enablement as the content changes, attaches the engine's pictures once per media session, and turns
/// a press into a request to `CallActions`. It never creates, mutes or ends a session by itself, so closing the
/// window cannot end a call (V4); the next content arrives from the registry's snapshots.
package final class CallViewController: NSViewController {
    /// What the window shows now.
    package private(set) var content: CallWindowContent
    /// What a press asks for.
    private let actions: any CallActions
    /// The pictures of the engine.
    private let surfaces: any CallVideoSurfaces
    /// The device menu.
    private let deviceMenu: CallDeviceMenu
    /// Where the device menu opens.
    private let menus: any MenuPresenting
    /// The names shown for the other side.
    private let labels: any CallLabels
    /// The tasks a press starts; they end with the window.
    private let tasks = ModelTasks()
    /// The control bar's buttons.
    private var buttons: [CallControl: CallControlButton] = [:]
    /// The control bar.
    private let controlBar = NSStackView()
    /// The name of the other side.
    private let nameLabel = NSTextField(labelWithString: "")
    /// The status line.
    private let statusLabel = NSTextField(labelWithString: "")
    /// The area holding the pictures.
    private let pictureArea = NSView()
    /// The call waiting entries.
    private let waitingStack = NSStackView()
    /// The media session whose pictures are attached.
    private var attached: MediaSessionID?
    /// Whether the window can be seen.
    private var visibility = WindowVisibility.hidden

    /// A controller for `content`; presses go to `actions`.
    package init(
        content: CallWindowContent, actions: any CallActions, surfaces: any CallVideoSurfaces, deviceMenu: CallDeviceMenu,
        menus: any MenuPresenting, labels: any CallLabels
    ) {
        self.content = content
        self.actions = actions
        self.surfaces = surfaces
        self.deviceMenu = deviceMenu
        self.menus = menus
        self.labels = labels
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The button of `control`, once the view is loaded.
    package func button(for control: CallControl) -> CallControlButton? {
        loadViewIfNeeded()
        return buttons[control]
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

    /// The call waiting rows shown in the window.
    package private(set) var waitingRows: [RingMirrorView] = []

    /// Builds the window's views: labels, picture area, call waiting entries and the control bar.
    override package func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 360))
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(CallStrings.windowTitle)
        nameLabel.font = LegacyStyle.callNameFont
        nameLabel.alignment = .center
        statusLabel.font = LegacyStyle.callStatusFont
        statusLabel.textColor = FabricColor.color(.secondaryLabel)
        statusLabel.alignment = .center
        pictureArea.wantsLayer = true
        pictureArea.layer?.backgroundColor = LegacyStyle.callPictureBackground.cgColor
        pictureArea.layer?.cornerRadius = 10
        pictureArea.layer?.masksToBounds = true
        pictureArea.translatesAutoresizingMaskIntoConstraints = false
        pictureArea.setContentHuggingPriority(.defaultLow, for: .vertical)
        waitingStack.orientation = .vertical
        waitingStack.spacing = 6
        controlBar.orientation = .horizontal
        controlBar.spacing = 16
        for state in content.controls {
            let button = CallControlButton(state: state) { [weak self] control in
                self?.perform(control)
            }
            buttons[state.control] = button
            controlBar.addArrangedSubview(button)
        }
        let stack = NSStackView(views: [nameLabel, statusLabel, waitingStack, pictureArea, controlBar])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            pictureArea.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            pictureArea.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
        ])
        view = root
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

    /// Applies new content: labels, the control bar, the pictures and the waiting entries.
    package func apply(_ content: CallWindowContent, waiting: [RingMirrorContent]) {
        self.content = content
        if isViewLoaded {
            show(content)
            showWaiting(waiting)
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
            let next: MuteState = facts.camera == .muted ? .unmuted : .muted
            tasks.spawn { await actions.setMute(.camera, next, in: room) }
        case .hangUp:
            tasks.spawn { await actions.hangUp(in: room) }
        case .answer:
            tasks.spawn { await actions.answer(in: room) }
        case .decline:
            tasks.spawn { await actions.decline(in: room) }
        case .devices:
            if let anchor = buttons[.devices] {
                menus.show(deviceMenu.makeMenu(), below: anchor)
            }
        case .screenShare:
            return
        }
    }

    /// Shows the content in the labels, the bar and the picture area.
    private func show(_ content: CallWindowContent) {
        nameLabel.stringValue = labels.name(of: content.facts.counterpart, in: content.facts.room).revealForDisplay()
        statusLabel.stringValue = content.status
        for state in content.controls {
            buttons[state.control]?.apply(state)
        }
        switch content.picture {
        case .audioOnly: pictureArea.isHidden = true
        case .video: pictureArea.isHidden = false
        }
        attachPictures(content)
        sampleQuality()
    }

    /// Attaches the remote picture and the local preview of the call's media session once.
    private func attachPictures(_ content: CallWindowContent) {
        guard attached != content.facts.session else {
            return
        }
        attached = content.facts.session
        pictureArea.subviews.forEach { $0.removeFromSuperview() }
        pictureArea.layer?.sublayers = nil
        guard let session = content.facts.session, case .video = content.picture else {
            return
        }
        if let remote = surfaces.remoteVideo(for: session) {
            remote.translatesAutoresizingMaskIntoConstraints = false
            remote.setAccessibilityElement(false)
            pictureArea.addSubview(remote)
            NSLayoutConstraint.activate([
                remote.leadingAnchor.constraint(equalTo: pictureArea.leadingAnchor),
                remote.trailingAnchor.constraint(equalTo: pictureArea.trailingAnchor),
                remote.topAnchor.constraint(equalTo: pictureArea.topAnchor),
                remote.bottomAnchor.constraint(equalTo: pictureArea.bottomAnchor),
            ])
        }
        if let preview = surfaces.localPreview(for: session) {
            let holder = PreviewHolder(layer: preview)
            pictureArea.addSubview(holder)
            NSLayoutConstraint.activate([
                holder.widthAnchor.constraint(equalToConstant: 144), holder.heightAnchor.constraint(equalToConstant: 96),
                holder.trailingAnchor.constraint(equalTo: pictureArea.trailingAnchor, constant: -10),
                holder.bottomAnchor.constraint(equalTo: pictureArea.bottomAnchor, constant: -10),
            ])
        }
    }

    /// Tells the engine whether the window can be seen.
    private func sampleQuality() {
        guard let session = content.facts.session else {
            return
        }
        surfaces.setQualitySampling(visibility, for: session)
    }

    /// Replaces the call waiting entries.
    private func showWaiting(_ entries: [RingMirrorContent]) {
        waitingRows.forEach { $0.removeFromSuperview() }
        waitingRows = entries.map { entry in
            let name = labels.name(of: entry.facts.counterpart, in: entry.facts.room)
            let room = entry.facts.room
            return RingMirrorView(content: entry, name: name) { [weak self] control in
                self?.performWaiting(control, in: room)
            }
        }
        waitingRows.forEach { waitingStack.addArrangedSubview($0) }
    }

    /// Answers or declines the call waiting of `room`.
    private func performWaiting(_ control: CallControl, in room: RoomId) {
        let actions = actions
        switch control {
        case .answer: tasks.spawn { await actions.answer(in: room) }
        case .decline: tasks.spawn { await actions.decline(in: room) }
        case .microphone, .camera, .screenShare, .devices, .hangUp: return
        }
    }
}

/// The view that hosts the layer of the local camera preview.
private final class PreviewHolder: NSView {
    /// A holder drawing `layer` with rounded corners.
    init(layer previewLayer: CALayer) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        previewLayer.frame = bounds
        previewLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(previewLayer)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }
}
