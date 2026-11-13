package import AppKit
package import FabricUI

/// The sheets a window holds, as the account's scope and the window's prompts end them (DESIGN.md 3.19): AppKit's
/// `NSWindow`, which shows the first sheet begun and queues the ones begun after it, attaching each once the one before
/// ended; a test stands in a queue of its own (`WindowSheets`).
@MainActor
package protocol SheetHolding: AnyObject {
    /// The sheet shown now, if any.
    var attachedSheet: NSWindow? { get }
    /// Every sheet the window holds: the one shown, then the ones queued behind it.
    var sheets: [NSWindow] { get }
    /// Ends `sheet`, shown or queued, with `returnCode`.
    func endSheet(_ sheet: NSWindow, returnCode: NSApplication.ModalResponse)
}

/// An AppKit window holds its sheets itself.
extension NSWindow: SheetHolding {}

/// Where the window's sheets begin and which window holds them: AppKit's own in the running app (`AppKitSheets`); a
/// gating test never asks the window server (docs/TESTING.md 2 "UI"), so it stands in a queue that holds sheets as
/// AppKit does. Only the account's scope and the window's prompts begin sheets through it (lint L40).
@MainActor
package protocol WindowSheets: AnyObject {
    /// Begins `sheet` on `window`, queued behind a sheet already there. Only a `SheetWindow` can be begun, so every
    /// sheet tells VoiceOver what opened.
    func begin(_ sheet: SheetWindow, on window: NSWindow)
    /// Begins `sheet` on `window`, queued the same way; `ended` hears the response it ended with.
    func begin(_ sheet: SheetWindow, on window: NSWindow, ended: @escaping @MainActor (NSApplication.ModalResponse) -> Void)
    /// What holds `window`'s sheets.
    func holder(of window: NSWindow) -> any SheetHolding
}

/// AppKit's sheets: `beginSheet(_:completionHandler:)` on the window itself.
package final class AppKitSheets: WindowSheets {
    /// The running app's sheets.
    package init() {}

    /// Begins `sheet` on `window`.
    package func begin(_ sheet: SheetWindow, on window: NSWindow) {
        sheet.begin(on: window)
    }

    /// Begins `sheet` on `window`; `ended` hears its response.
    package func begin(_ sheet: SheetWindow, on window: NSWindow, ended: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        sheet.begin(on: window, ended: ended)
    }

    /// The window itself.
    package func holder(of window: NSWindow) -> any SheetHolding {
        window
    }
}
