package import AppKit
package import FabricCore

/// The floating panel of a call (DESIGN.md 3.25.4, ES 1.6.7).
///
/// One controller per room shows `CallViewController` in an `NSPanel` at `.floating` level with a full-size content
/// view, a transparent titlebar and no visible title, so the dark `callStage` runs under the traffic lights as Slack's
/// huddle window does. Its appearance is `.darkAqua` in both system appearances, so glass, labels and menus take their
/// dark look over video. The video window opens at 960 x 600 pt, resizable down to 480 x 300; the audio window is
/// 360 x 300 pt and not resizable. Closing the panel only hides it: the session belongs to the registry, and ending the
/// call is End's request (V4). The controller reports the close to its owner, which forgets the window of an ended
/// call.
package final class CallWindowController: NSWindowController, NSWindowDelegate {
    /// The room of the call.
    package let room: RoomId
    /// The window's content.
    package let callViewController: CallViewController
    /// Told when the user closes the panel.
    private let onClose: (RoomId) -> Void
    /// The layout the panel is sized for.
    private var sizedFor: CallLayout?

    /// A panel for the call of `room` showing `callViewController`; `onClose` hears about the user closing it.
    package init(room: RoomId, callViewController: CallViewController, onClose: @escaping (RoomId) -> Void) {
        self.room = room
        self.callViewController = callViewController
        self.onClose = onClose
        let panel = CallPanel(
            contentRect: CGRect(origin: .zero, size: CallWindowLayout.videoSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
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
        callViewController.closeWindow = { [weak panel] in panel?.performClose(nil) }
        fit(callViewController.content.layout)
        panel.title = callViewController.windowTitle
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Applies new content and sizes the panel for its layout: the video window's frame when the call gains video, the
    /// audio window's when it has none; the ended window keeps its frame.
    package func apply(_ content: CallWindowContent) {
        callViewController.apply(content)
        fit(content.layout)
        window?.title = callViewController.windowTitle
    }

    /// Sizes the panel for `layout`, around its centre.
    private func fit(_ layout: CallLayout) {
        guard let window, sizedFor != layout else {
            return
        }
        let size: CGSize
        switch layout {
        case .video:
            size = CallWindowLayout.videoSize
            window.styleMask.insert(.resizable)
            window.contentMinSize = CallWindowLayout.videoMinimum
        case .audio:
            size = CallWindowLayout.audioSize
            window.styleMask.remove(.resizable)
            window.contentMinSize = size
        case .ended:
            guard sizedFor == nil else {
                sizedFor = layout
                return
            }
            size = CallWindowLayout.audioSize
            window.styleMask.remove(.resizable)
            window.contentMinSize = size
        }
        sizedFor = layout
        let titlebar = window.frame.height - window.contentLayoutRect.height
        callViewController.titleCentre = titlebar > 0 ? (titlebar / 2).rounded() : 16
        let current = window.frame
        let frame = window.frameRect(forContentRect: CGRect(origin: .zero, size: size))
        window.setFrame(
            CGRect(x: current.midX - frame.width / 2, y: current.midY - frame.height / 2, width: frame.width, height: frame.height), display: false)
    }

    /// Shows the panel in front without taking the keyboard from the window the user is typing in; a panel that
    /// is only built (`SurfaceDisplay.held`) stays off screen.
    package func present(_ display: SurfaceDisplay) {
        switch display {
        case .onScreen: window?.orderFrontRegardless()
        case .held: return
        }
    }

    /// Reports the close.
    package func windowWillClose(_ notification: Notification) {
        onClose(room)
    }
}

/// The call window's panel: dark in both appearances (3.25.4). Whatever appearance it is given keeps its contrast and
/// takes its dark form, so the window stays dark when the system's appearance is light, and Increase Contrast still
/// reaches it.
final class CallPanel: NSPanel {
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
