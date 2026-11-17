package import AppKit

/// The menu a control last built in its action and popped up, kept for the acceptance driver's in-app backend
/// (`MenuCapture`) while it listens in a test copy.
///
/// A menu built in an action and shown with `popUp(positioning:at:in:)` exists only while it tracks, and a test copy is
/// never the frontmost application, so macOS closes it at once or never shows its items to an outside client. Kept here,
/// the driver reads its items and picks one as for a menu the control carries: what the press built, validated by the
/// app, never shown. Nothing is kept unless the driver listens, so the app keeps nothing.
@MainActor
package enum BuiltMenus {
    /// Whether menus are kept: from the moment the in-app driver listens (`SuiteDriverListener.start`).
    package static var keeping = false
    /// The last menu kept and the view it was built below.
    private static var last: KeptMenu?

    /// Keeps `menu`, built below `anchor` by the control's action, while the driver listens.
    package static func record(_ menu: NSMenu, builtFor anchor: NSView) {
        guard keeping else {
            return
        }
        last = KeptMenu(menu: menu, anchor: anchor)
    }

    /// The last menu built below `view`, if that is the view the last kept menu was built below.
    package static func menu(builtFor view: NSView) -> NSMenu? {
        guard let last, let anchor = last.anchor, anchor === view else {
            return nil
        }
        return last.menu
    }

    /// Forgets the kept menu (tests).
    package static func forget() {
        last = nil
    }
}

/// A kept menu and, weakly, the view it was built below.
@MainActor
private final class KeptMenu {
    /// The menu.
    let menu: NSMenu
    /// The view it was built below, while it exists.
    weak var anchor: NSView?

    /// A kept menu.
    init(menu: NSMenu, anchor: NSView) {
        self.menu = menu
        self.anchor = anchor
    }
}
