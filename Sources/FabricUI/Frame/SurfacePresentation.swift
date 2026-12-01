package import AppKit

/// Whether panels and sheets reach the window server (ES 1.13, E8; backbone 3.7, CR-W13-41): the running app orders
/// them on screen, while in-process tests and the app scene record them off screen, so no test depends on the attached
/// displays, the window server's load or another test's panels.
///
/// The autocomplete popup and the composer's sheets take one value from their owner. Off screen a
/// panel still becomes the home of the first responder (focus works without a window device) and its content is laid
/// out; only the ordering is replaced by an entry in the recorder, and a sheet waits in the recorder for the test to
/// answer it. The app role's windows use the same value through `InterfaceParts.presentation`.
///
/// ```swift
/// let recorder = SurfaceRecorder()
/// let composer = ComposerController(..., presentation: .offscreen(recorder))
/// composer.textView.insertText("@al")
/// #expect(recorder.isVisible(.autocompletePopup))
/// ```
nonisolated package enum SurfacePresentation: Sendable, Equatable {
    /// The running app: panels are ordered front and sheets run on their window.
    case onScreen
    /// In process: panels and sheets are recorded in the recorder and never ordered.
    case offscreen(SurfaceRecorder)

    /// The same case, and for `offscreen` the same recorder.
    package static func == (lhs: SurfacePresentation, rhs: SurfacePresentation) -> Bool {
        switch (lhs, rhs) {
        case (.onScreen, .onScreen): true
        case (.offscreen(let left), .offscreen(let right)): left === right
        case (.onScreen, .offscreen), (.offscreen, .onScreen): false
        }
    }
}

/// A panel, sheet or window shown through a `SurfacePresentation`: what a `SurfaceRecorder` names.
nonisolated package enum PresentedSurface: Sendable, Hashable {
    /// The composer's autocomplete popup.
    case autocompletePopup
    /// The composer's emoji picker popover.
    case emojiPicker
    /// The composer's sticker picker popover (DESIGN.md C57).
    case stickerPicker
    /// A question of the composer as a sheet (unknown command, send as file, link address).
    case composerPrompt
    /// The app's main window, brought forward (and opened when closed) by a route from outside it: the Dock and its
    /// menu, Window › Fabric, the last state of an activation, the call window's name capsule.
    case mainWindow
    /// A Quick Look or player window showing a file.
    case mediaViewer
    /// Ask to Join's request popover ([C66]), under a directory row's or a space browser row's button.
    case askToJoinPopover
    /// The Settings window.
    case settings
    /// The Help window (Help › Fabric Help).
    case help
    /// A poll's Poll Details popover ([C66], [C44]).
    case pollDetails
}

extension SurfacePresentation {
    /// Shows a centered dialog within its parent, recording it without ordering windows in an offscreen composition.
    package func attach(_ dialog: SheetWindow, to parent: NSWindow, as surface: PresentedSurface?, onEnd: @escaping () -> Void) {
        switch self {
        case .onScreen:
            dialog.beginCentered(on: parent, orderFront: true) { _ in onEnd() }
        case .offscreen(let recorder):
            if let surface { recorder.recordShown(surface) }
            dialog.beginCentered(on: parent, orderFront: false) { _ in
                if let surface { recorder.recordHidden(surface) }
                onEnd()
            }
        }
    }

    /// Brings `controller`'s window forward, opening it when it is closed, once it is placed on the display the run
    /// asks for (`screen`, `WindowScreenPlacement`); off screen, records that `surface` would have been ordered front.
    package func orderFront(_ controller: NSWindowController, as surface: PresentedSurface, screen: WindowScreenPlacement = .process) {
        switch self {
        case .onScreen: screen.showWindow(controller)
        case .offscreen(let recorder): recorder.recordShown(surface)
        }
    }

    /// Shows Ask to Join's `content` in a transient popover whose arrow points at `anchor` (`FormPopovers.show`); off
    /// screen, where AppKit shows no popover, records it as shown and keeps it, so a test fills and sends it as the user
    /// would (`SurfaceRecorder.askToJoin`), and its own dismissal hides it.
    package func showPopover(_ content: AskToJoinPopoverController, from anchor: NSView) {
        switch self {
        case .onScreen:
            FormPopovers.show(content, from: anchor)
        case .offscreen(let recorder):
            recorder.recordShown(.askToJoinPopover)
            recorder.askToJoin = content
            content.dismiss = { [weak recorder, weak content] in
                guard let recorder, recorder.askToJoin === content else {
                    return
                }
                recorder.askToJoin = nil
                recorder.recordHidden(.askToJoinPopover)
            }
        }
    }
}

extension SurfacePresentation {
    /// Shows Poll Details' `list` in a transient popover whose arrow points at `anchor`; off screen, where AppKit shows no
    /// popover, records it as shown and keeps it (`SurfaceRecorder.pollDetails`), and its own dismissal hides it.
    package func showPollDetails(_ list: PopoverListController, from anchor: NSView) {
        switch self {
        case .onScreen:
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = list
            popover.contentSize = list.presentationSize
            list.resize = { [weak popover] size in popover?.contentSize = size }
            list.dismiss = { [weak popover] in popover?.performClose(nil) }
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .maxY : .minY)
        case .offscreen(let recorder):
            recorder.pollDetails?.dismiss?()
            recorder.recordShown(.pollDetails)
            recorder.pollDetails = list
            list.dismiss = { [weak recorder, weak list] in
                guard let recorder, recorder.pollDetails === list else {
                    return
                }
                // The owner hears first: the recorder holds the list's last reference.
                list?.closed()
                recorder.pollDetails = nil
                recorder.recordHidden(.pollDetails)
            }
        }
    }
}

/// One thing a surface did off screen, in the order it happened.
nonisolated package enum SurfaceEvent: Sendable, Equatable {
    /// The surface would have been ordered front.
    case shown(PresentedSurface)
    /// The surface would have been ordered out.
    case hidden(PresentedSurface)
    /// The surface's sheet would have begun on its window; it waits for `answerSheet(with:)`.
    case sheetBegan(PresentedSurface)
    /// The test answered the surface's sheet with the response.
    case sheetAnswered(PresentedSurface, NSApplication.ModalResponse)
    /// This page would have opened in the default browser (an account-management link, a browser step's page).
    case openedInBrowser(URL)
}

/// How `SurfaceRecorder.answerSheet(with:)` ended.
nonisolated package enum SheetAnswer: Sendable, Equatable {
    /// The oldest pending sheet got the response.
    case answered(PresentedSurface)
    /// No sheet was pending.
    case noSheetPending
}

/// What the panels and sheets of an off-screen presentation did (ES 1.13): which surfaces show, every show, hide and
/// sheet in order, the pages that would have opened in the default browser, and the sheets still waiting for an
/// answer, which a test gives in place of the user.
///
/// A test asserts `isVisible(_:)` instead of a panel's `isVisible` and never reads `NSApp.windows`, which another
/// concurrently running test's panels would change.
package final class SurfaceRecorder {
    /// Every show, hide and sheet, oldest first.
    package private(set) var events: [SurfaceEvent] = []
    /// The surfaces shown and not hidden since.
    private var visible: Set<PresentedSurface> = []
    /// The sheets begun and not answered yet, oldest first.
    private var sheets: [RecordedSheet] = []
    /// Ask to Join's popover while it would show (`showPopover`), which a test fills and sends.
    package fileprivate(set) var askToJoin: AskToJoinPopoverController?
    /// Poll Details while it would show (`showPollDetails`).
    package fileprivate(set) var pollDetails: PopoverListController?

    /// An empty recorder.
    package init() {}

    /// Whether `surface` was shown and not hidden since.
    package func isVisible(_ surface: PresentedSurface) -> Bool {
        visible.contains(surface)
    }

    /// The alert of the oldest sheet waiting for an answer, absent when none waits; a test fills its accessory field
    /// before answering.
    package var pendingSheet: NSAlert? {
        sheets.first?.alert
    }

    /// Answers the oldest pending sheet with `response`, as the user's click would, and runs its completion.
    @discardableResult
    package func answerSheet(with response: NSApplication.ModalResponse) -> SheetAnswer {
        guard !sheets.isEmpty else {
            return .noSheetPending
        }
        let sheet = sheets.removeFirst()
        events.append(.sheetAnswered(sheet.surface, response))
        sheet.completion(response)
        return .answered(sheet.surface)
    }

    /// Records that `surface` would have been ordered front.
    func recordShown(_ surface: PresentedSurface) {
        visible.insert(surface)
        events.append(.shown(surface))
    }

    /// Records that `surface` would have been ordered out.
    func recordHidden(_ surface: PresentedSurface) {
        visible.remove(surface)
        events.append(.hidden(surface))
    }

    /// Records that `url` would have opened in the default browser.
    package func recordOpenedInBrowser(_ url: URL) {
        events.append(.openedInBrowser(url))
    }

    /// The pages that would have opened in the default browser, oldest first.
    package var openedInBrowser: [URL] {
        events.compactMap { event in
            if case .openedInBrowser(let url) = event {
                return url
            }
            return nil
        }
    }

    /// Records a sheet of `surface` showing `alert`; `completion` runs when the test answers it.
    func recordSheet(_ surface: PresentedSurface, alert: NSAlert, completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        sheets.append(RecordedSheet(surface: surface, alert: alert, completion: completion))
        events.append(.sheetBegan(surface))
    }
}

/// One sheet waiting in a `SurfaceRecorder`.
private struct RecordedSheet {
    /// The surface whose sheet it is.
    let surface: PresentedSurface
    /// The alert shown.
    let alert: NSAlert
    /// Runs with the answer.
    let completion: @MainActor (NSApplication.ModalResponse) -> Void
}
