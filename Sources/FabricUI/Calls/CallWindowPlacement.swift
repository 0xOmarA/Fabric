package import AppKit
internal import FabricComponents

/// Where a call window opens and how its frame is kept from one call to the next (DESIGN.md 3.25.4).
///
/// The first video window opens at 960 x 600 pt centred on the main window's screen; the first audio window at the top
/// trailing corner of that screen's visible frame, 16 pt in, where Slack floats its mini window. Both stay inside the
/// visible frame, so nothing of the window, its control row or End lies under the Dock or the menu bar. Each layout's
/// frame is saved when the user moves or resizes the window and when it closes, and the next window of that layout
/// opens where the last one was left; when the run asks for the built-in display (`WindowScreenPlacement`) and that
/// frame lies on another display, the window opens moved onto the built-in one, before it ever shows, and saves no
/// frame from then on, so the frame the user left is still there for the next run.
///
/// ```swift
/// let placement = CallWindowPlacement(frames: DefaultsCallWindowFrames(), screen: { mainWindow.screen?.visibleFrame })
/// let controller = CallWindowController(room: room, callViewController: content, placement: placement) { _ in }
/// ```
package struct CallWindowPlacement {
    /// The inset of the audio window from the visible frame's top trailing corner.
    package static let audioInset = CallVisualMetrics.miniWindowInset
    /// Where frames are kept.
    package let frames: any CallWindowFrames
    /// The visible frame of the main window's screen, when a main window is open.
    private let screen: () -> CGRect?
    /// The display the run asks windows to open on (`WindowScreenPlacement`): where a window opens while no main
    /// window is open, and where a window restored to a frame saved on another display is moved.
    package let runScreen: WindowScreenPlacement

    /// A placement keeping frames in `frames` and opening windows on the screen whose visible frame `screen` gives, or
    /// while it gives none, on the display `runScreen` asks for.
    package init(
        frames: any CallWindowFrames = MemoryCallWindowFrames(), screen: @escaping () -> CGRect? = { nil },
        runScreen: WindowScreenPlacement = .process
    ) {
        self.frames = frames
        self.screen = screen
        self.runScreen = runScreen
    }

    /// The visible frame windows open in: the main window's screen's, else the built-in screen's when the run asks for
    /// it (`WindowScreenPlacement`), else the main screen's.
    package var visibleFrame: CGRect {
        screen() ?? runScreen.targetVisibleFrame ?? NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? CallVisualMetrics.fallbackVisibleFrame
    }

    /// The frame a window of `layout` whose frame is `size` first opens at in the visible frame `visible`: the video
    /// window centred, the audio window at the top trailing corner 16 pt in; either one shrunk to fit inside.
    package static func frame(_ size: CGSize, for layout: CallLayout, in visible: CGRect) -> CGRect {
        let width = min(size.width, visible.width)
        let height = min(size.height, visible.height)
        switch layout {
        case .video:
            return CGRect(x: (visible.midX - width / 2).rounded(), y: (visible.midY - height / 2).rounded(), width: width, height: height)
        case .audio, .ended:
            return CGRect(x: visible.maxX - audioInset - width, y: visible.maxY - audioInset - height, width: width, height: height)
        }
    }
}

/// Where the frames of the call windows are kept, one per layout (3.25.4: "its frame is saved"). A saved frame is read,
/// never applied: the call window gives itself the frame it ends at in one step (`WindowScreenPlacement.place(_:at:)`),
/// so a window on screen never shows at a saved frame on another display first.
package protocol CallWindowFrames: AnyObject {
    /// The frame saved for windows of `layout`, nil when none is saved.
    func frame(of layout: CallLayout) -> CGRect?
    /// Saves `window`'s frame for windows of `layout`.
    func save(_ window: NSWindow, as layout: CallLayout)
}

/// Frames in the user's defaults through AppKit's frame strings (`saveFrame(usingName:)`, `setFrameUsingName(_:)`), which
/// keep the screen a frame was on and bring a frame back onto a screen that still exists. One name per layout, so the
/// video window and the audio window each come back where they were left.
package final class DefaultsCallWindowFrames: CallWindowFrames {
    /// Frames under the app's names.
    package init() {}

    /// The frame saved under the layout's name, as AppKit restores it (onto a screen that still exists), read through
    /// a panel of the call window's style that is never shown, so no window on screen takes it.
    package func frame(of layout: CallLayout) -> CGRect? {
        let reader = NSPanel(contentRect: CGRect(origin: .zero, size: CallWindowLayout.videoSize), styleMask: CallPanel.style, backing: .buffered, defer: true)
        reader.isReleasedWhenClosed = false
        return reader.setFrameUsingName(Self.name(of: layout)) ? reader.frame : nil
    }

    /// Saves the frame under the layout's name.
    package func save(_ window: NSWindow, as layout: CallLayout) {
        window.saveFrame(usingName: Self.name(of: layout))
    }

    /// The frame name of `layout`'s windows; the ended window keeps the frame of the layout it ended in.
    static func name(of layout: CallLayout) -> NSWindow.FrameAutosaveName {
        switch layout {
        case .video: "FabricCallVideoWindow"
        case .audio, .ended: "FabricCallAudioWindow"
        }
    }
}

/// Frames kept for the life of the process: the surfaces tests build off screen, which must not write the user's defaults.
package final class MemoryCallWindowFrames: CallWindowFrames {
    /// The saved frames by layout.
    package private(set) var frames: [CallLayout: CGRect] = [:]

    /// Nothing saved.
    package init() {}

    /// The saved frame of `layout`.
    package func frame(of layout: CallLayout) -> CGRect? {
        frames[layout]
    }

    /// Keeps `window`'s frame for `layout`.
    package func save(_ window: NSWindow, as layout: CallLayout) {
        frames[layout] = window.frame
    }
}
