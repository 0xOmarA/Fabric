internal import AppKit
internal import FabricComponents
internal import FabricUI

/// What the window shows while another account chosen in the account menu opens (C-134: the menu closed and the
/// previous account stayed in reach, with nothing on screen, until the opener answered). A switch that answers within
/// the loading delay changes nothing here; a longer one puts the list pane's skeleton over the sidebar and the
/// transcript's skeleton over the conversation, each pane's own content hidden, so nothing of the account being left
/// can be pressed or reached from the keyboard. The cover ends as the switch ends, whatever its answer.
///
/// ```swift
/// let cover = AccountSwitchCover(sidebar: (sidebar.view, sidebar.body), pane: (pane.view, pane.body), contrast: .standard)
/// cover.show()
/// cover.end()
/// ```
@MainActor
final class AccountSwitchCover {
    /// A pane the cover goes over: its view and the content it hides.
    typealias Pane = (view: NSView, body: NSView)

    /// The sidebar's view and list.
    private let sidebar: Pane
    /// The conversation pane's view and content.
    private let pane: Pane
    /// The display options' contrast for the skeletons' ink.
    private let contrast: ContrastSetting
    /// The skeletons shown, with the content each hid (only content this cover hid is shown again).
    private var shown: [(skeleton: NSView, hid: NSView?)] = []

    /// A cover for `sidebar` and `pane`, drawn with `contrast`.
    init(sidebar: Pane, pane: Pane, contrast: ContrastSetting) {
        self.sidebar = sidebar
        self.pane = pane
        self.contrast = contrast
    }

    /// Whether the skeletons are up.
    var isShown: Bool {
        !shown.isEmpty
    }

    /// Puts the skeletons over both panes, once.
    func show() {
        guard shown.isEmpty else {
            return
        }
        let listWidth = sidebar.view.bounds.width
        let list = SkeletonView(
            shapes: SkeletonView.listRows(paneWidth: listWidth), surface: .listPane, contrast: contrast, frame: sidebar.view.bounds)
        let rows = max(Int(pane.view.bounds.height / max(SkeletonView.transcriptHeight(count: 1), 1)), 1)
        let transcript = SkeletonView(
            shapes: SkeletonView.transcriptRows(count: rows), surface: .card, fade: .towardBottom, contrast: contrast, frame: pane.view.bounds)
        shown = [cover(sidebar, with: list), cover(pane, with: transcript)]
    }

    /// Takes the skeletons down and shows again the content they hid.
    func end() {
        for (skeleton, hid) in shown {
            skeleton.removeFromSuperview()
            hid?.isHidden = false
        }
        shown = []
    }

    /// Hides `target`'s content, if it shows, and puts `skeleton` over its view.
    private func cover(_ target: Pane, with skeleton: SkeletonView) -> (skeleton: NSView, hid: NSView?) {
        let hid: NSView? = target.body.isHidden ? nil : target.body
        hid?.isHidden = true
        skeleton.autoresizingMask = [.width, .height]
        target.view.addSubview(skeleton)
        return (skeleton, hid)
    }
}
