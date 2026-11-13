package import AppKit
package import SwiftUI

/// The window of every sheet the app builds: it tells Accessibility its title, so VoiceOver announces what opened.
///
/// AppKit gives an attached sheet no accessibility name at all: VoiceOver and every reader from outside see an unnamed
/// `AXSheet`, whether the sheet's title bar is shown or hidden and whatever its title is (measured on macOS 27 from
/// outside, by process id, 2026-11-13: a sheet titled "Probe" read title "" and description ""; overriding
/// `accessibilityTitle()` named it, and so did the accessibility setters). This window answers its current title, or its
/// content controller's, for both (`sheetName`), so a title that follows its controller (a sign-in page's, a first-run
/// page's, the details sheet's page) stays the name. A sheet without either keeps AppKit's answer.
///
/// ```swift
/// let sheet = SheetWindow(contentViewController: controller)   // the window's title follows controller.title
/// ```
@MainActor
package final class SheetWindow: NSWindow {
    /// The sheet's name: the window's title, else its content controller's (a window given its controller after it was
    /// built, as the details sheet's, does not take the controller's title); nil while neither has one.
    package var sheetName: String? {
        if !title.isEmpty {
            return title
        }
        guard let named = contentViewController?.title, !named.isEmpty else {
            return nil
        }
        return named
    }

    /// The sheet's name, while it has one.
    override package func accessibilityTitle() -> String? {
        sheetName ?? super.accessibilityTitle()
    }

    /// The sheet's name, while it has one: what VoiceOver reads as the sheet's name.
    override package func accessibilityLabel() -> String? {
        sheetName ?? super.accessibilityLabel()
    }

    /// Attaches this sheet to `parent`, `ended` hearing its response. With `WindowSheets.begin` (which takes a
    /// `SheetWindow`) and `begin(_:on:ended:)` for alerts, the only places a window becomes a sheet: the source walk of
    /// `SheetNamingGuardTests` refuses a raw `beginSheet` or `beginSheetModal` anywhere else, so no unnamed sheet can be
    /// attached.
    package func begin(on parent: NSWindow, ended: (@MainActor (NSApplication.ModalResponse) -> Void)? = nil) {
        guard let ended else {
            parent.beginSheet(self)
            return
        }
        parent.beginSheet(self) { response in
            MainActor.assumeIsolated {
                ended(response)
            }
        }
    }

    /// Names `alert`'s window by its message (`name`) and begins it as a sheet on `window`, `ended` hearing its
    /// response: every alert sheet the app shows.
    package static func begin(_ alert: NSAlert, on window: NSWindow, ended: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        name(alert.window, alert.messageText)
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                ended(response)
            }
        }
    }

    /// Names `window`, a sheet the app does not build itself (an `NSAlert`'s, the window SwiftUI hosts a sheet in),
    /// `name` for Accessibility, as `SheetWindow` names itself; an empty name leaves it as it is.
    package static func name(_ window: NSWindow, _ name: String) {
        guard !name.isEmpty else {
            return
        }
        window.setAccessibilityTitle(name)
        window.setAccessibilityLabel(name)
    }
}

/// Naming the sheet a view is the content of.
extension View {
    /// Names the sheet this view is the content of `name` for Accessibility (`SheetWindow.name`): SwiftUI hosts a sheet
    /// in a window of its own, which AppKit leaves unnamed. Put it on a `.sheet`'s content.
    package func sheetName(_ name: String) -> some View {
        background(SheetNameMarker(name: name))
    }
}

/// The view behind a sheet's content that names the window it lands in.
private struct SheetNameMarker: NSViewRepresentable {
    /// The sheet's name.
    let name: String

    /// The view that names the window.
    func makeNSView(context: Context) -> SheetNameView {
        SheetNameView(name: name)
    }

    /// Hands a changed name to the view, which renames its window.
    func updateNSView(_ view: SheetNameView, context: Context) {
        view.name = name
    }
}

/// Names its window `name` when it joins one and whenever the name changes.
package final class SheetNameView: NSView {
    /// The name its window gets.
    package var name: String {
        didSet {
            rename(from: oldValue)
        }
    }

    /// Gives the window the name, when it has changed from `old` and the view is in a window.
    private func rename(from old: String) {
        guard name != old, let window = host else {
            return
        }
        SheetWindow.name(window, name)
    }

    /// The window it is in, as AppKit hands it over (`viewWillMove(toWindow:)`).
    private weak var host: NSWindow?

    /// A view naming its window `name`.
    package init(name: String) {
        self.name = name
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Names the window it is joining.
    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        host = newWindow
        if let newWindow {
            SheetWindow.name(newWindow, name)
        }
    }
}

/// A view controller presents a form sheet so that the sheet is named.
extension NSViewController {
    /// Presents `sheet` as a sheet over this controller's window: AppKit builds that window, and the form sheet names it
    /// by its title. The only way a view controller is presented as a sheet (the source walk of `SheetNamingGuardTests`
    /// refuses a raw `presentAsSheet` anywhere else), so the type keeps every such sheet named.
    package func presentSheet(_ sheet: FormSheetController) {
        presentAsSheet(sheet)
    }
}
