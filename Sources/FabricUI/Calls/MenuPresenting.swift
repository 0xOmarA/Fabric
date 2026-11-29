package import AppKit
internal import FabricComponents
internal import FabricPlatform

/// Where a menu opens when its button is pressed.
///
/// Showing a menu runs the system's menu tracking loop until the user picks or dismisses, so the call window
/// reaches it through this protocol and a test substitutes a recorder that returns at once.
package protocol MenuPresenting {
    /// Opens `menu` below `anchor` and calls `closed` once it has closed, so the control that opened it stops showing it
    /// open.
    func show(_ menu: NSMenu, below anchor: NSView, closed: @escaping @MainActor () -> Void)
}

extension MenuPresenting {
    /// Opens `menu` below `anchor`, for a caller that draws nothing while it is open.
    package func show(_ menu: NSMenu, below anchor: NSView) {
        show(menu, below: anchor) {}
    }
}

/// The system's pop-up menu, opened on the main queue's next turn, once the press that asked for it returned.
///
/// `NSMenu.popUp(positioning:at:in:)` runs the menu's tracking loop until the menu closes. Called from the button's
/// action, it would hold the press itself open: an Accessibility press (VoiceOver's, Full Keyboard Access's, an
/// automation's) would get no answer while the menu is open, time out with `kAXErrorCannotComplete`, and find no
/// way into the menu meanwhile. So the press returns first and the menu opens right after it.
package struct PopUpMenuPresenter: MenuPresenting {
    /// What opens a menu below a view; the system's pop-up outside tests.
    private let pop: @MainActor (NSMenu, NSView) -> Void
    /// Offers a kept menu to the driver's press-pick (`MenuBuiltAtPress.offer`), as AppKit's pop-up call would.
    private let offer: @MainActor (NSMenu) -> Bool?

    /// A presenter that opens menus on screen.
    package init() {
        self.init { menu, anchor in
            let stage = FormKit.window(of: anchor)?.contentView.map { anchor.convert($0.bounds, from: $0) } ?? anchor.bounds
            let origin = CallMenuPlacement.origin(anchor: anchor.bounds, stage: stage, flipped: anchor.isFlipped)
            menu.popUp(positioning: nil, at: origin, in: anchor)
        }
    }

    /// A presenter that opens menus with `pop` and offers a kept one to `offer` (tests).
    package init(pop: @escaping @MainActor (NSMenu, NSView) -> Void, offer: @escaping @MainActor (NSMenu) -> Bool? = { MenuBuiltAtPress.offer($0) }) {
        self.pop = pop
        self.offer = offer
    }

    /// Pops the menu up at the lower left corner of `anchor` once the caller, the button's action, has returned, and
    /// calls `closed` when the pop-up returns, which it does once the menu has closed.
    ///
    /// In a test copy, where the acceptance driver listens, the menu is kept for the driver (`BuiltMenus`) instead of
    /// popped up: a copy is never the frontmost application, and a pop-up there tracks until the copy quits. On the turn
    /// the pop-up would come, a press-pick that waits for the menu its press builds (`MenuBuiltAtPress`) is offered it, as
    /// at AppKit's pop-up call (N28L-20: the call window's device chevrons "built no menu within 5 s").
    package func show(_ menu: NSMenu, below anchor: NSView, closed: @escaping @MainActor () -> Void) {
        if BuiltMenus.keeping {
            BuiltMenus.record(menu, builtFor: anchor)
            let offer = offer
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    _ = offer(menu)
                    closed()
                }
            }
            return
        }
        let pop = pop
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                pop(menu, anchor)
                closed()
            }
        }
    }
}
