package import AppKit
package import FabricCore

/// The floating panel of a call (DESIGN.md 3.25.4, ES 1.6.7).
///
/// One controller per room shows `CallViewController` in an `NSPanel` at `.floating` level with a full-size content
/// view, a transparent titlebar and no visible title, so Slack's aubergine title band runs under the traffic lights as
/// Slack's huddle window does. Its appearance is `.darkAqua` in both system appearances, so labels and menus take their
/// dark look over the aubergine. The large window opens at 960 x 600 pt, resizable down to 480 x 300, centred on the
/// main window's screen; the small window is Slack's mini window, 388 x 270 pt, its smallest and largest size, at the
/// top trailing corner of that screen's visible frame, 16 pt in. Both keep the resizable style, so the title bar's zoom
/// button stays Slack's green in the small window (`huddles/031`, `huddles/037`) instead of the system's disabled grey,
/// which a window without the style gets; zooming the small window shows the large one, as its size button does. A
/// window of one size has no resize edge: AppKit gives none of its edges a resize direction, so none shows a resize
/// cursor. The call's media chooses the size until the user switches it with the title's size button. Each size's frame
/// is saved as the user moves or resizes the window and when it closes, and the next window of that size opens there
/// (`CallWindowPlacement`); a panel the run's placement moved saves none, and while the run has a target (it asks for
/// the built-in display beside another one) neither does a panel in its first place, so such a run never replaces the
/// frame the user left (`WindowScreenPlacement`). Closing the panel only hides it: the session
/// belongs to the registry, and ending the call is End's request (V4). The controller reports the close to its owner,
/// which forgets the window of an ended call.
package final class CallWindowController: NSWindowController, NSWindowDelegate {
    /// The room of the call.
    package let room: RoomId
    /// The window's content.
    package let callViewController: CallViewController
    /// Told when the user closes the panel.
    private let onClose: (RoomId) -> Void
    /// Where the panel opens and where its frames are kept.
    private let placement: CallWindowPlacement
    /// The size the panel is sized for.
    private var sizedFor: CallWindowSize?
    /// The layout whose frame the panel has: the video or the audio window's; the ended window keeps the one it ended in.
    private var framedAs: CallLayout?
    /// Told when the user minimises the panel (`true`) or brings it back from the Dock (`false`): the call capsule shows
    /// while the window is hidden (3.25.2).
    package var minimisedChanged: (RoomId, Bool) -> Void = { _, _ in }

    /// A panel for the call of `room` showing `callViewController`, opened and kept as `placement` says; `onClose`
    /// hears about the user closing it.
    package convenience init(
        room: RoomId, callViewController: CallViewController, placement: CallWindowPlacement = CallWindowPlacement(),
        onClose: @escaping (RoomId) -> Void
    ) {
        let panel = CallPanel(contentRect: CGRect(origin: .zero, size: CallWindowLayout.videoSize), styleMask: CallPanel.style, backing: .buffered, defer: true)
        self.init(room: room, callViewController: callViewController, placement: placement, panel: panel, onClose: onClose)
    }

    /// The controller of `panel` (a test's recorder of the frames it is given) for the call of `room`.
    init(room: RoomId, callViewController: CallViewController, placement: CallWindowPlacement, panel: CallPanel, onClose: @escaping (RoomId) -> Void) {
        self.room = room
        self.callViewController = callViewController
        self.placement = placement
        self.onClose = onClose
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.contentViewController = callViewController
        super.init(window: panel)
        panel.delegate = self
        callViewController.installShortcuts(in: panel.shortcuts)
        callViewController.closeWindow = { [weak panel] in panel?.performClose(nil) }
        fit()
        callViewController.sizeChanged = { [weak self] in
            self?.fit()
        }
        panel.title = callViewController.windowTitle
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Applies new content and sizes the panel for its size: the large window's frame when the call gains video, the
    /// small window's when it has none, unless the user chose a size; the ended window keeps its frame.
    package func apply(_ content: CallWindowContent) {
        callViewController.apply(content)
        fit()
        window?.title = callViewController.windowTitle
    }

    /// Sizes and places the panel for the controller's size: the saved frame of that size's windows, moved onto the
    /// display the run asks for when it was saved on another one (a run without the request saved it there), else its
    /// first place on the main window's screen. The ended window keeps the frame the call ended in. The panel takes its
    /// frame once (`WindowScreenPlacement.place(_:at:)`): one on screen, as the call gains video or the user switches its
    /// size, goes straight to the frame it ends at, never by way of a saved frame on another display. While the run has
    /// a target (`WindowScreenPlacement.target`: it asks for the built-in display beside another one), a first place
    /// counts as placed (`PlacedFrameKeeping`): it lies on a display the run chose (the main window's, which the placement
    /// moved, or the built-in one), so the panel saves no frame. With no target (no request, or the built-in display
    /// alone) the first place is the user's own display, and its frame is saved as the user leaves it. The first place
    /// goes through the placement too, so a main window that still lies on another display (shown before the watch moved
    /// it) never takes the call window there.
    private func fit() {
        let wanted = callViewController.windowSize
        guard let window, sizedFor != wanted else {
            return
        }
        let first = sizedFor == nil
        if callViewController.content.layout == .ended, !first {
            return
        }
        sizedFor = wanted
        let framed: CallLayout
        switch wanted {
        case .large:
            framed = .video
            window.contentMinSize = CallWindowLayout.videoMinimum
            window.contentMaxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        case .small:
            framed = .audio
            // One size, smallest and largest: the window keeps `.resizable`, so its zoom button stays enabled and green,
            // and AppKit gives none of its edges a resize direction, so no edge shows a resize cursor.
            window.contentMinSize = CallWindowLayout.audioSize
            window.contentMaxSize = CallWindowLayout.audioSize
        }
        framedAs = framed
        let titlebar = window.frame.height - window.contentLayoutRect.height
        callViewController.titleCentre = titlebar > 0 ? (titlebar / 2).rounded() : 16
        let content = framed == .video ? CallWindowLayout.videoSize : CallWindowLayout.audioSize
        let size = window.frameRect(forContentRect: CGRect(origin: .zero, size: content)).size
        if let saved = placement.frames.frame(of: framed) {
            let sized = framed == .audio && saved.size != size ? CGRect(x: saved.minX, y: saved.maxY - size.height, width: size.width, height: size.height) : saved
            placement.runScreen.place(window, at: sized)
        } else {
            if placement.runScreen.target != nil, let panel = window as? any PlacedFrameKeeping {
                panel.wasPlaced = true
            }
            placement.runScreen.place(window, at: CallWindowPlacement.frame(size, for: framed, in: placement.visibleFrame))
        }
    }

    /// Saves the frame of the layout the panel has, unless the run's placement moved the panel (`PlacedFrameKeeping`):
    /// a frame on the display the run asks for is never saved over the one the user left.
    private func saveFrame() {
        guard let window, let framedAs, !((window as? any PlacedFrameKeeping)?.wasPlaced ?? false) else {
            return
        }
        placement.frames.save(window, as: framedAs)
    }

    /// Shows the panel in front without taking the keyboard from the window the user is typing in: in front of every
    /// application in the shipping app, among the app's own windows in a test copy (`SurfaceDisplay.order(_:)`); a panel
    /// that is only built (`SurfaceDisplay.held`) stays off screen.
    package func present(_ display: SurfaceDisplay) {
        display.order(window)
    }

    /// Brings the panel back: out of the Dock when it is minimised, then in front, as Window › Call Window, the in-call
    /// item and the call capsule's avatar do (3.25.2). A panel that is only built stays off screen and reports the
    /// change at once.
    package func bringBack(_ display: SurfaceDisplay) {
        switch display {
        case .onScreen, .amongOwnWindows:
            if window?.isMiniaturized == true {
                window?.deminiaturize(nil)
            }
            display.order(window)
        case .held:
            minimisedChanged(room, false)
        }
    }

    /// The zoom button of the small window shows the large window, as the title's size button does; the large window
    /// zooms as any window does.
    package func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        guard callViewController.windowSize == .small, callViewController.content.layout != .ended else {
            return true
        }
        callViewController.toggleSize()
        return false
    }

    /// The user minimised the panel: the call goes on and the capsule shows.
    package func windowDidMiniaturize(_ notification: Notification) {
        minimisedChanged(room, true)
    }

    /// The panel came back from the Dock.
    package func windowDidDeminiaturize(_ notification: Notification) {
        minimisedChanged(room, false)
    }

    /// Saves the frame the user moved the panel to.
    package func windowDidMove(_ notification: Notification) {
        saveFrame()
    }

    /// Saves the frame the user resized the panel to.
    package func windowDidEndLiveResize(_ notification: Notification) {
        saveFrame()
    }

    /// Saves the frame and reports the close.
    package func windowWillClose(_ notification: Notification) {
        saveFrame()
        onClose(room)
    }
}

/// The call window's panel: dark in both appearances (3.25.4). Whatever appearance it is given keeps its contrast and
/// takes its dark form, so the window stays dark when the system's appearance is light, and Increase Contrast still
/// reaches it. Its controller saves its frames itself, so it notes when the run's placement moved it
/// (`PlacedFrameKeeping`), and the controller saves none from then on.
class CallPanel: NSPanel, PlacedFrameKeeping, ShortcutWindowDispatching {
    /// The panel's style: titled, closable, miniaturizable and resizable, its content under the title bar.
    static let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]

    /// Whether the run's placement moved the panel (`WindowScreenPlacement`).
    var wasPlaced = false

    /// This panel's call controls.
    let shortcuts = ShortcutDispatcher()

    /// Whether the focused input method is composing text.
    var isComposing: Bool {
        (firstResponder as? any NSTextInputClient)?.hasMarkedText() == true
    }

    /// Whether a sheet is taking the call panel's keyboard input.
    var isUnderSheet: Bool {
        attachedSheet != nil
    }

    /// Gives the call controls the first chance to answer configured key equivalents.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isComposing {
            firstResponder?.keyDown(with: event)
            return true
        }
        let answer = shortcuts.handle(
            event, textHasFocus: firstResponder is any NSTextInputClient,
            hasMarkedText: isComposing, windowUnderSheet: isUnderSheet)
        return answer == .handled || super.performKeyEquivalent(with: event)
    }

    /// The appearance, always a dark one.
    override var appearance: NSAppearance? {
        get { super.appearance }
        set { super.appearance = NSAppearance(named: Self.dark(newValue)) }
    }

    /// The dark form of `appearance`: the high-contrast dark appearance for a high-contrast one, dark Aqua otherwise.
    static func dark(_ appearance: NSAppearance?) -> NSAppearance.Name {
        let names: [NSAppearance.Name] = [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]
        let match = appearance?.bestMatch(from: names)
        return match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua ? .accessibilityHighContrastDarkAqua : .darkAqua
    }
}
