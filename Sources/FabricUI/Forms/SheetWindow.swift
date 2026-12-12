package import AppKit
internal import FabricComponents
internal import FabricCore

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
package final class SheetWindow: NSWindow, ShortcutWindowDispatching {
    /// Commands of the form currently taking the sheet's keyboard.
    package let shortcuts = ShortcutDispatcher()

    /// Whether the sheet comes and goes in one frame, with no slide or fade (the details panel, DESIGN Motion rule 2):
    /// over the main window it shows as the window's child over a dim of the window's own, both in the same turn, since
    /// AppKit's sheets fade in over about 110 ms and, told not to animate, hold the sheet off screen for the length of
    /// the fade (B-11, measured 2026-11-27). The main window treats it as its attached sheet (`ShellWindow`).
    package var presentsAtOnce = false
    /// Preferred size for a centered dialog, fitted inside its parent each time the parent resizes.
    package var centeredSize: CGSize?
    /// Whether a centered dialog sits as Slack's modals do: centred in the window less the overlay's room, a ring outside it.
    package var usesSlackOverlay = false
    /// The room a centered dialog keeps clear of the window's edges; nil keeps the usual margin all round.
    package var centeredInsets: NSEdgeInsets?
    /// Whether the main window dims under the sheet shown at once; when not, its scrim only takes the clicks.
    package var dimsWindow = true {
        didSet { presentedScrim?.dimsBackground = dimsWindow }
    }
    /// The dim over the parent while the sheet shows at once.
    package var scrimRole: ColourRole = .modalScrim
    package var scrimFade = ModalScrimView.standardFade
    /// The size of a form that takes the place of the previous dialog.
    private var replacementSize: CGSize?
    /// The preceding dialog, kept open for its operation while its replacement is visible.
    private weak var coveredDialog: SheetWindow?
    /// Gives a control recording a keystroke first refusal.
    package var captureKey: (NSEvent) -> Bool = { _ in false }
    /// Whether the dialog can close while a nested system sheet is beginning.
    package var canClose: () -> Bool = { true }
    /// The window this sheet shows over at once, while it does: the main window, or a sheet shown on it (a prompt over the
    /// details sheet).
    package private(set) weak var presentedOver: NSWindow?
    /// Hears the response of the sheet shown at once, once.
    private var presentedEnded: (@MainActor (NSApplication.ModalResponse) -> Void)?
    /// The dim over the main window's content while the sheet shows at once.
    private var presentedScrim: ModalScrimView?
    /// Follows the main window's size while the sheet shows at once.
    private var presentedResize: NotificationObservation?
    /// A frame change made by placement itself is not a new size requested by the content.
    private var placing = false
    /// A queued resize notification can arrive after placement finished. That fitted height is temporary.
    private var fittedHeight: CGFloat?
    /// Centres a centered dialog again when its content changes its height.
    private var ownResize: NotificationObservation?
    /// The parent's focused control before this dialog took the keyboard.
    private weak var previousFocus: NSResponder?
    private weak var previousList: NSView?
    private var restoreListCursor: (() -> Void)?
    /// The dim over this sheet's page while a form shows over it as AppKit's sheet (Add People over the details sheet).
    private var formScrim: ModalScrimView?
    /// The forms shown over this sheet as AppKit's sheets, shown or queued: the dim stays while any is.
    private var dimmedFor: [ObjectIdentifier] = []

    /// Routes a configured key to the active sheet's controls.
    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        if captureKey(event) { return true }
        if isComposing {
            firstResponder?.keyDown(with: event)
            return true
        }
        return takesDialogClose(event) || takeHostedFormShortcut(event) || takesRegisteredShortcut(event) || super.performKeyEquivalent(with: event)
    }

    /// Routes keys AppKit delivers directly to the sheet.
    override package func sendEvent(_ event: NSEvent) {
        // A sheet shown at once over this one keeps presses and keys from it, as an AppKit sheet keeps them from its window.
        if presentedSheet != nil, Self.isHeldInput(event) {
            return
        }
        if !captureKey(event), !takesDialogClose(event), !takeHostedFormShortcut(event), !takesRegisteredShortcut(event) {
            super.sendEvent(event)
        }
    }

    /// Command-W closes the active centered dialog, even without a native close button.
    private func takesDialogClose(_ event: NSEvent) -> Bool {
        guard centeredSize != nil || replacementSize != nil, event.type == .keyDown, !isComposing,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              event.charactersIgnoringModifiers == "w"
        else { return false }
        performClose(nil)
        return true
    }

    /// An Escape no control took reaches the window as a plain key, which AppKit never turns into `cancelOperation`.
    override package func keyDown(with event: NSEvent) {
        if Self.isPlainEscape(event), !isComposing {
            cancelOperation(nil)
            return
        }
        super.keyDown(with: event)
    }

    /// Whether `event` is Escape with no modifier held.
    package static func isPlainEscape(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.keyCode == 53 && event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
    }

    /// Escape dismisses a centered reference dialog after its focused control passes it on.
    override package func cancelOperation(_ sender: Any?) {
        if centeredSize != nil || replacementSize != nil { performClose(sender) } else { super.cancelOperation(sender) }
    }

    /// Close the top dialog before the window it covers.
    override package func performClose(_ sender: Any?) {
        guard attachedSheet == nil, canClose() else { return }
        if presentedOver != nil { close() } else { super.performClose(sender) }
    }

    /// A sheet without a title bar, drawn as Slack's dialog with its own corners, still takes the keyboard.
    override package var canBecomeKey: Bool {
        styleMask.contains(.titled) ? super.canBecomeKey : true
    }

    /// Dismiss a custom attachment through its parent so its dim and input block are removed.
    override package func close() {
        if presentedOver != nil { dismissPresented(.cancel) }
        super.close()
    }

    /// Whether `event` is a press, drag, scroll or key a window does not take while a sheet is up over it.
    private static func isHeldInput(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown,
            .otherMouseUp, .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .magnify, .swipe, .rotate:
            true
        default:
            false
        }
    }

    /// Creates a sheet with its SwiftUI content's natural size before AppKit displays the window.
    package convenience init(fitting controller: NSViewController) {
        self.init(contentViewController: controller)
        if let hosted = controller as? any SwiftUISheetSizing {
            setContentSize(hosted.sheetFittingSize)
        }
    }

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
        if let dialog = parent as? SheetWindow, dialog.sheetParent != nil, dialog.attachedSheet == nil {
            replacementSize = frame.size
            useCenteredAppearance()
            present(over: dialog, orderFront: true, ended: ended)
            return
        }
        if centeredSize != nil, parent is ShellWindow, parent.attachedSheet == nil {
            beginCentered(on: parent, orderFront: true, ended: ended)
            return
        }
        if presentsAtOnce, parent is ShellWindow || parent is SheetWindow {
            present(over: parent, orderFront: true, ended: ended)
            return
        }
        // A form over a sheet dims the sheet under it, as that sheet dims the main window: in dark the two cards are a
        // few levels apart, so the form's edge was hard to find over the details page (C-430).
        let under = parent as? SheetWindow
        under?.dim(for: self)
        let key = ObjectIdentifier(self)
        parent.beginSheet(self) { [weak under] response in
            MainActor.assumeIsolated {
                under?.undim(for: key)
                ended?(response)
            }
        }
    }

    /// Mounts a centered dialog, also in an offscreen composition that records its presentation.
    package func beginCentered(on parent: NSWindow, orderFront: Bool, ended: (@MainActor (NSApplication.ModalResponse) -> Void)? = nil) {
        guard presentedOver == nil, parent.attachedSheet == nil else { return }
        useCenteredAppearance()
        present(over: parent, orderFront: orderFront, ended: ended)
    }

    /// Gives centered utilities and their replacement forms the same fixed, rounded edge.
    private func useCenteredAppearance() {
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        contentView?.wantsLayer = true
        contentView?.layer?.cornerRadius = AppKitConfirmationLayout.radius
        contentView?.layer?.masksToBounds = true
    }

    /// Dims this sheet's page for `sheet`, a form shown over it as AppKit's sheet.
    private func dim(for sheet: NSWindow) {
        dimmedFor.append(ObjectIdentifier(sheet))
        guard formScrim == nil, let page = contentView else {
            return
        }
        let scrim = ModalScrimView()
        scrim.frame = page.bounds
        scrim.autoresizingMask = [.width, .height]
        page.addSubview(scrim, positioned: .above, relativeTo: nil)
        formScrim = scrim
    }

    /// Takes the dim away once no form it was for shows over this sheet.
    private func undim(for sheet: ObjectIdentifier) {
        dimmedFor.removeAll { $0 == sheet }
        guard dimmedFor.isEmpty else {
            return
        }
        formScrim?.removeFromSuperview()
        formScrim = nil
    }

    /// Shows the sheet over `shell` in this turn: the dim over the whole window (title bar and toolbar too), then the sheet as its child, centred
    /// under the toolbar where AppKit places a sheet, taking the keyboard; `ended` hears the response.
    private func present(over shell: NSWindow, orderFront: Bool, ended: (@MainActor (NSApplication.ModalResponse) -> Void)?) {
        animationBehavior = .none
        presentedOver = shell
        presentedEnded = ended
        previousFocus = shell.firstResponder
        if let view = previousFocus as? NSView, let document = view.enclosingScrollView?.documentView,
           document is NSTableView || document is NSCollectionView {
            previousList = document
        }
        restoreListCursor = ((previousFocus as? RoomListTableView) ?? (previousList as? RoomListTableView))?.dialogFocus()
        if let dialog = shell as? SheetWindow, dialog.sheetParent != nil {
            coveredDialog = dialog
            dialog.alphaValue = 0
        } else if let host = (shell as? ShellWindow)?.frameView ?? shell.contentView {
            let scrim = ModalScrimView(clear: !dimsWindow, role: scrimRole)
            scrim.fade = scrimFade
            scrim.frame = host.bounds
            scrim.autoresizingMask = [.width, .height]
            host.addSubview(scrim, positioned: .above, relativeTo: nil)
            scrim.fadeIn(edges: usesSlackOverlay)
            presentedScrim = scrim
        }
        placeOver(shell)
        let sizeHost = centeredSize == nil && replacementSize == nil ? shell : root(of: shell)
        presentedResize = NotificationObservation(center: .default, names: [NSWindow.didResizeNotification], object: sizeHost, delivery: .duringPost) {
            [weak self, weak shell] in
            guard let self, let shell else { return }
            self.placeOver(shell)
        }
        if centeredSize != nil {
            ownResize = NotificationObservation(center: .default, names: [NSWindow.didResizeNotification], object: self, delivery: .duringPost) {
                [weak self, weak shell] in
                guard let self, !placing, let shell, let preferred = self.centeredSize,
                      self.frame.height != fittedHeight, preferred.height != self.frame.height else { return }
                self.centeredSize = CGSize(width: preferred.width, height: self.frame.height)
                self.placeOver(shell)
            }
        }
        shell.addChildWindow(self, ordered: .above)
        NotificationCenter.default.post(name: NSWindow.willBeginSheetNotification, object: shell)
        if orderFront { makeKeyAndOrderFront(nil) }
    }

    /// The whole Fabric window limits the size of a nested utility, even above a much smaller dialog.
    private func root(of parent: NSWindow) -> NSWindow {
        var window = parent
        while let parent = window.sheetParent { window = parent }
        return window
    }

    /// Keeps SwiftUI's content fitting inside the same bounds as the replacement presentation.
    override package func setContentSize(_ size: NSSize) {
        guard let parent = presentedOver, let preferred = replacementSize else {
            super.setContentSize(size)
            return
        }
        replacementSize = CGSize(width: preferred.width, height: size.height)
        placeOver(parent)
    }

    /// Centres the sheet across `shell`, its top at the toolbar's foot (a sheet's own top where it has none).
    private func placeOver(_ shell: NSWindow) {
        guard !placing else { return }
        placing = true
        defer { placing = false }
        if let preferred = centeredSize ?? replacementSize {
            let edges = centeredInsets ?? NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
            let whole = root(of: shell).frame
            let available = usesSlackOverlay ? slackOverlayRoom(in: whole) : NSRect(x: whole.minX + edges.left, y: whole.minY + edges.bottom,
                                   width: whole.width - edges.left - edges.right, height: whole.height - edges.top - edges.bottom)
            let width = min(preferred.width, available.width)
            let measured = (contentViewController as? FormSheetController)?.fit(in: CGSize(width: width, height: available.height))
            let size = CGSize(width: width, height: min(measured ?? preferred.height, available.height))
            let fitted = NSRect(x: (available.midX - size.width / 2).rounded(), y: (available.midY - size.height / 2).rounded(),
                                width: size.width, height: size.height)
            fittedHeight = fitted.height
            if frame != fitted { setFrame(fitted, display: true) }
            if usesSlackOverlay, let scrim = presentedScrim {
                scrim.ringAround = scrim.convert(shell.convertFromScreen(fitted), from: nil)
            }
            return
        }
        let top = shell.frame.minY + shell.contentLayoutRect.maxY
        setFrameOrigin(NSPoint(x: (shell.frame.midX - frame.width / 2).rounded(), y: (top - frame.height).rounded()))
    }

    /// The part of `window` (screen coordinates) left once Slack's overlay takes its room.
    private func slackOverlayRoom(in window: NSRect) -> NSRect {
        let side = AppKitFormLayout.Modal.overlaySide
        return NSRect(x: window.minX + side, y: window.minY + side, width: window.width - 2 * side,
                      height: window.height - AppKitFormLayout.Modal.overlayTop - side)
    }

    /// Takes the sheet shown at once down in this turn, the dim with it, gives the main window the keyboard back and
    /// answers `response`.
    package func dismissPresented(_ response: NSApplication.ModalResponse) {
        guard let shell = presentedOver else {
            return
        }
        while let child = attachedSheet {
            endSheet(child, returnCode: .cancel)
            if attachedSheet === child { break }
        }
        presentedOver = nil
        replacementSize = nil
        presentedResize = nil
        ownResize = nil
        presentedScrim?.fadeOut()
        presentedScrim = nil
        shell.removeChildWindow(self)
        orderOut(nil)
        coveredDialog?.alphaValue = 1
        coveredDialog = nil
        if shell.isVisible {
            shell.makeKey()
        }
        let candidates = [previousFocus as? NSView, previousList].compactMap { $0 }
        for view in candidates where FormKit.window(of: view) === shell && !view.isHiddenOrHasHiddenAncestor &&
            (view as? NSControl)?.isEnabled != false {
            if shell.makeFirstResponder(view) { break }
        }
        restoreListCursor?()
        restoreListCursor = nil
        previousFocus = nil
        previousList = nil
        NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: shell)
        let listener = presentedEnded
        presentedEnded = nil
        listener?(response)
    }

    /// The sheet shown over this sheet as its child in one frame (a prompt over the details sheet), if one shows.
    package var presentedSheet: SheetWindow? {
        childWindows?.lazy.compactMap { $0 as? SheetWindow }.first { $0.presentedOver === self }
    }

    /// AppKit's attached sheet, else the sheet shown at once over this one, as `ShellWindow` answers: a prompt over the
    /// details sheet shows at once, since an AppKit sheet begun on it as the one before was ending stayed off screen
    /// (B11, 2026-11-28).
    override package var attachedSheet: NSWindow? {
        super.attachedSheet ?? presentedSheet
    }

    /// The owning window of a native or custom sheet.
    override package var sheetParent: NSWindow? { presentedOver ?? super.sheetParent }

    /// AppKit's sheets, and the sheet shown at once over this one.
    override package var sheets: [NSWindow] {
        super.sheets + (presentedSheet.map { [$0] } ?? [])
    }

    /// The sheet shown at once first among the Accessibility children, where AppKit lists its own sheet.
    override package func accessibilityChildren() -> [Any]? {
        if let sheet = presentedSheet { return [Self.exposedDialog(sheet)] }
        return super.accessibilityChildren()
    }

    /// Skips any dialog replaced by the current step so assistive tools reach one visible surface.
    package static func exposedDialog(_ sheet: NSWindow) -> NSWindow {
        var shown = sheet
        while shown.alphaValue == 0, let child = shown.attachedSheet { shown = child }
        return shown
    }

    /// Ends `sheet`: the sheet shown at once leaves in this turn, AppKit's own as AppKit ends it.
    override package func endSheet(_ sheet: NSWindow, returnCode: NSApplication.ModalResponse) {
        if let shown = presentedSheet, shown === sheet {
            shown.dismissPresented(returnCode)
            return
        }
        undim(for: ObjectIdentifier(sheet))
        super.endSheet(sheet, returnCode: returnCode)
    }

    /// Ends `sheet` with AppKit's default response.
    override package func endSheet(_ sheet: NSWindow) {
        endSheet(sheet, returnCode: .stop)
    }

    /// A sheet shown at once belongs to its main window for Accessibility, as AppKit's sheets do.
    override package func accessibilityParent() -> Any? {
        var parent = presentedOver
        while parent?.alphaValue == 0 { parent = parent?.sheetParent }
        return parent ?? super.accessibilityParent()
    }

    /// Whether `element` is a sheet shown at once, which the application does not list as a window of its own.
    package static func isPresentedSheet(_ element: Any) -> Bool {
        (element as? SheetWindow)?.presentedOver != nil
    }

    /// Lets a macOS panel occupy the dialog's place, returning the visibility it will restore on dismissal.
    package func hideForNativePanel() -> (() -> Void)? {
        guard sheetParent != nil, attachedSheet == nil, alphaValue > 0 else { return nil }
        alphaValue = 0
        return { [weak self] in self?.alphaValue = 1 }
    }

    /// A sheet shown at once reads as the sheet it is.
    override package func accessibilityRole() -> NSAccessibility.Role? {
        presentedOver == nil ? super.accessibilityRole() : .sheet
    }


    /// Names `alert`'s window by its message (`name`) and begins it as a sheet on `window`, `ended` hearing its
    /// response: every alert sheet the app shows.
    package static func begin(_ alert: NSAlert, on window: NSWindow, ended: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        name(alert.window, alert.messageText)
        let reveal = (window as? SheetWindow)?.hideForNativePanel()
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                reveal?()
                ended(response)
            }
        }
    }

    /// Names `window`, a sheet the app does not build itself (an `NSAlert`'s, the window SwiftUI hosts a sheet in),
    /// `name` for Accessibility, as `SheetWindow` names itself; an empty name leaves it as it is.
    package static func name(_ window: NSWindow, _ name: String) {
        if (window.sheetParent != nil || window is SheetWindow), !name.isEmpty, window.title != name {
            window.title = name
        }
        SheetNameView.name(window, name)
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
