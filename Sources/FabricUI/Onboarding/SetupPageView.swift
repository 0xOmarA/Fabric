package import AppKit
package import FabricComponents
internal import FabricMedia
internal import FabricPresentation

/// The sign-in and setup page (DESIGN 3.22.1, 3.22.2), drawn as Slack's sign-in page (`states/001`, `states/002`, gallery
/// `02-desktop-onboarding/01`): one `cardBackground` page under the transparent title bar with a 400 pt column centred
/// across it and running down from the top as Slack's does, its header centred 38 pt from the page's top as Slack's
/// brand mark, its title free to run 600 pt wide as Slack's headline does. The page's primary is the aubergine button under
/// its fields, the window's default button, and its leading button (Back, Cancel, Skip for Now) is Slack's quiet text
/// button at the column's foot, which Escape presses; there is no footer bar. It draws exactly what its `SetupPage`
/// holds; the column scrolls only when the page is taller than the window, and then opens at its top. A first-run page
/// (`SetupLayout.step`) is Slack's onboarding step instead: a 660 pt column 77 pt in from the leading edge, everything
/// in it at its leading edge, and the buttons on one row under the parts. Nothing in it is glass. The main window shows
/// the page over its whole content while no account is signed in; a narrower page keeps 20 pt beside the column.
///
/// A page change keeps the text fields and the region pop-up the window made: the one being edited stays in the window
/// with its text, caret and selection, and a page with another title moves focus to its first empty field or method
/// button when the focus was on the page. A busy state disables the fields, which ends the editing; when it ends on a
/// page that keeps its title, the focus goes back: to the refused field with its text selected after a refusal of input
/// (3.22.13), otherwise to the field that was being edited, with its caret and selection, so the user types again
/// without clicking; a focus the user moved outside the page stays where it is. A wrong password or code shakes its
/// field (3.22.12: three swings of 6 pt over 0.3 s) only without Reduce Motion. Tab and Shift-Tab walk the page's
/// controls in reading order (the fields, and with Keyboard Navigation on the buttons), even in a window that does not
/// recalculate its key-view loop.
///
/// ```swift
/// let view = SetupPageView(page: SetupPages.page(for: model.state, context: context), appIcon: NSApp.applicationIconImage, options: window.options)
/// view.onAction = { action in flow.perform(action) }
/// ```
package final class SetupPageView: SetupPageLayoutView {
    /// The page's size where nothing else gives one: the main window's default content size, where Fabric shows the
    /// page while no account is signed in.
    package static let contentSize = NSSize(width: MetricToken.windowDefault.numbers[0], height: MetricToken.windowDefault.numbers[1])
    /// Centre of the sign-in page's header.
    package static let headerCentre = SetupPageMetrics.headerCentre
    /// Top of the sign-in page's title.
    package static let titleTop = SetupPageMetrics.titleTop
    /// Inset of a full-width onboarding step.
    package static let stepLeadingInset = SetupPageMetrics.stepLeadingInset

    /// The page drawn.
    package private(set) var page: SetupPage
    /// What a control asks for.
    package var onAction: (SetupAction) -> Void = { _ in }
    /// What a field now holds, after each edit.
    package var onEdit: (SetupFieldID, String) -> Void = { _, _ in }
    /// An entry a limited field refused (`SetupField.limit`): what it was, for the page to say.
    package var onRefused: (SetupFieldID, RefusedEntry) -> Void = { _, _ in }
    /// The display options' contrast, which Fabric's own colours follow.
    package var contrast: ContrastSetting = .standard {
        didSet { rebuild() }
    }
    /// The display options' motion, from the source the page was given (the window's) and kept with it: under Reduce
    /// Motion a refused field does not shake and the status row's and the primary's spinners stand still.
    package var motion: MotionSetting {
        didSet {
            if motion != oldValue {
                rebuild()
            }
        }
    }
    /// The registration with the display options' source, which keeps `motion` current.
    private var optionsRegistration: DisplayOptionsRegistration?
    /// Whether Keyboard Navigation (System Settings > Keyboard) is on, read when Tab moves and when a click asks the region
    /// pop-up or a checkbox for the focus: with it off, Tab stops only at the page's text fields and neither takes the
    /// focus.
    package var keyboardNavigation: () -> Bool = { NSApp.isFullKeyboardAccessEnabled }
    /// The app icon step 1 shows.
    private let appIcon: NSImage?
    /// The page's native controls in their shared column.
    package var column: NSView { contentColumn }
    /// The overlay viewport present when the current page overflows.
    var scrollView: NSScrollView? { viewport }
    /// The sheet height needed to show this page without scrolling.
    var neededHeight: CGFloat { requiredColumnHeight }

    /// The leading button at the column's foot.
    package private(set) var leadingButton: SetupQuietButton?
    /// The primary under the fields.
    package private(set) var trailingButton: SetupPrimaryButton?
    /// The current footer actions identify which native controls can be retained.
    private var leadingAction: SetupAction?
    /// The current primary action.
    private var trailingAction: SetupAction?
    /// Controls from the previous layout that still have a chance to reappear during this build.
    private var availableMethods: [SetupMethodButton] = []
    /// A same-page update removed a focused action. Restore at the same position or at the preceding control.
    private var actionFocusIndex: Int?
    /// The text fields, kept while the window is open so typed text survives a page change.
    private var fields: [SetupFieldID: NSTextField] = [:]
    /// Each field's Slack box, kept with its field.
    private var boxes: [SetupFieldID: SetupFieldBox] = [:]
    /// Follows the window's first responder, so the box being edited draws its focus.
    private var responderObservation: NSKeyValueObservation?
    /// The refused field that shakes at the next layout.
    private var shakesField: SetupFieldID?
    /// The region select, made once like the fields, with its pop-up's target.
    private var regionSelectView: (select: SetupSelectBox, target: ClosureButtonTarget)?
    /// The width the rows were built at: the column's width at the page's width then.
    private(set) var rowWidth: CGFloat = SetupPageMetrics.columnWidth
    /// The width the title was built at.
    private var builtTitleWidth: CGFloat = SetupPageMetrics.titleWidth
    /// Keeps the controls' targets alive.
    private var targets: [ClosureButtonTarget] = []
    private(set) var showsDeviceCode = false
    private weak var deviceCodePlate: DeviceGrantCodeView?
    private var deviceCodeButton: ContentButton?
    private var revealsDeviceCode = false
    /// Whether the next layout scrolls an overflowing page to its top: the column just moved into the scroll view, or a
    /// page with another title is shown.
    private var scrollsToTop = false
    /// Whether the next layout moves focus to the page's first empty field or method button: a page with another
    /// title is shown, or the page is new.
    private var focusesPage = true
    /// The window the page is in, as `viewWillMove(toWindow:)` last said.
    private weak var hostWindow: NSWindow?
    /// The field being edited when a busy state began, and its selection, which the focus goes back to when it ends.
    private var editedBeforeBusy: (id: SetupFieldID, selection: NSRange)?
    /// Whether the next layout gives the focus back: a busy state ended, or a refusal of input appeared, on a page that
    /// kept its title.
    private var returnsFocus = false
    /// Where the page's announcements go (DESIGN.md 3.22.14, 3.32.6): the system's accessibility clients; tests record.
    package var poster: any AccessibilityPosting = SystemAccessibilityPoster()
    /// Whether VoiceOver runs, read before each announcement: nothing is announced while it does not.
    package var screenReader: any ScreenReaderStatus = SystemScreenReaderStatus()

    /// A page view drawing `page`, with `appIcon` as step 1's header, moving as `options` say: the window's display
    /// settings, never this Mac's read on the page's own.
    package init(page: SetupPage, appIcon: NSImage?, options: DisplayOptionsSource) {
        self.page = page
        self.appIcon = appIcon
        motion = options.options.motion
        super.init(frame: NSRect(origin: .zero, size: Self.contentSize), arrangement: page.layout.arrangement)
        rebuild()
        optionsRegistration = options.observe { [weak self] options in
            self?.motion = options.motion
        }
    }

    /// Cancels the observation of the display options.
    isolated deinit {
        optionsRegistration?.cancel()
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The size the page asks its window for: the main window's default content size, or a sheet's own, as tall as its
    /// page (`SetupSheetSize`).
    package var preferredSize = SetupPageView.contentSize {
        didSet { invalidateIntrinsicContentSize() }
    }

    /// The page's preferred size, which a hosting window or container fits.
    override package var intrinsicContentSize: NSSize {
        preferredSize
    }

    /// Draws `page` in place of the one shown; typed text stays in its fields, and the field being edited keeps its
    /// editing. A page with another title takes the focus at its first empty field or method button at the next layout.
    package func show(_ page: SetupPage) {
        guard page != self.page else {
            return
        }
        let shown = self.page
        if shown.parts.filter({ $0.isDeviceCode }) != page.parts.filter({ $0.isDeviceCode }) {
            showsDeviceCode = false
            revealsDeviceCode = false
            deviceCodeButton = nil
        }
        if !shown.isBusy, page.isBusy {
            editedBeforeBusy = editingField().flatMap { editing in
                fields.first { $0.value === editing.field }.map { ($0.key, editing.selection) }
            }
        }
        if page.title != shown.title {
            // The new page shows in one frame, every part final: no fade, no slide (DECISIONS.md, Motion 1-3).
            focusesPage = true
            scrollsToTop = true
            returnsFocus = false
        } else if !page.isBusy, shown.isBusy || (page.refusedField != nil && page.notice != shown.notice) {
            returnsFocus = true
        }
        if let refused = page.refusedField, page.refusalShakes, page.notice != shown.notice {
            shakesField = refused
        }
        if !page.isBusy, !returnsFocus {
            editedBeforeBusy = nil
        }
        self.page = page
        rebuild(keepsActionFocus: shown.title == page.title)
        announceChange(from: shown)
    }

    /// Tells VoiceOver what changed from `shown` to the page now (DESIGN.md 3.22.14, 3.23): a page with another title is
    /// announced by its title, followed by its kicker ("Get notified, Step 3 of 3"), since the button that moved the page
    /// on is gone and VoiceOver would otherwise say nothing of the new page; a page that keeps its title but says
    /// something else is announced by its new body; a notice that appears or changes (a
    /// status line, a refusal, a weather line) is announced by its sentence. Each once, at medium priority, and only
    /// while VoiceOver runs and the page is in a window.
    private func announceChange(from shown: SetupPage) {
        guard hostWindow != nil, screenReader.state == .running else {
            return
        }
        if page.title != shown.title {
            poster.announce(SetupPageView.spokenTitle(of: page), priority: .medium, from: self)
        } else if let body = page.body, body != shown.body, !body.words.isEmpty {
            poster.announce(body.words, priority: .medium, from: self)
        }
        if let notice = page.notice, notice != shown.notice, !notice.sentence.isEmpty {
            poster.announce(notice.sentence, priority: .medium, from: self)
        }
    }

    /// What VoiceOver reads for `page`'s title: the title, then the kicker after it where the page has one.
    package static func spokenTitle(of page: SetupPage) -> String {
        guard let kicker = page.kicker else {
            return page.title
        }
        return "\(page.title), \(kicker)"
    }

    /// Puts `values` into the fields that hold something else, as when the window opens again on a page the user had
    /// typed into.
    package func apply(_ values: [SetupFieldID: String]) {
        for (id, text) in values {
            guard let view = fields[id], view.stringValue != text else {
                continue
            }
            view.stringValue = text
            boxes[id]?.needsLayout = true
        }
    }

    /// The field `id` of the page, when the page shows it.
    package func field(_ id: SetupFieldID) -> NSTextField? {
        page.fields.contains { $0.id == id } ? fields[id] : nil
    }

    /// The Slack box of the field `id`, when the page shows it.
    package func box(of id: SetupFieldID) -> SetupFieldBox? {
        page.fields.contains { $0.id == id } ? boxes[id] : nil
    }

    /// The view that takes focus when the page appears: its first empty field, else its first method button, else its
    /// first field. Only the page's own methods count as method buttons: Keep Your Messages Safe's Copy and Save to File…
    /// are drawn as step buttons too, but belong to the recovery key, so with Last Group of the Key filled the field
    /// keeps the focus.
    package var initialFocus: NSView? {
        for field in page.fields {
            if let view = fields[field.id], view.stringValue.isEmpty {
                return view
            }
        }
        let methods = page.methods
        let firstMethod = column.subviews.lazy.compactMap { $0 as? SetupMethodButton }.first { methods.contains($0.method) }
        return firstMethod ?? page.fields.first.flatMap { fields[$0.id] }
    }

    // MARK: Building

    /// Rebuilds the column from `page` at the column's width now: its parts, the primary under the fields and the
    /// leading button at the foot. The fields and the region pop-up the page still shows stay where they are in the view
    /// tree, so the one being edited never leaves the window; only the views the page no longer shows are removed.
    private func rebuild(marksLayout: Bool = true, keepsActionFocus: Bool = true) {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        let focused = keepsActionFocus ? hostWindow?.firstResponder as? SetupPointerButton : nil
        let focusedIndex = focused.flatMap { button in keyViewOrder.firstIndex { $0 === button } }
        availableMethods = rows.flatMap(\.views).compactMap { $0 as? SetupMethodButton }
        targets = []
        shortcutControls = [:]
        shortcutMenuItems = [:]
        arrangement = page.layout.arrangement
        keepsFooterInView = page.footer.trailing?.action == .register
        rowWidth = fittedColumnWidth
        builtTitleWidth = fittedTitleWidth
        trailingButton = page.footer.trailing.map(primaryButton)
        leadingButton = page.footer.leading.map(quietButton)
        let builder = SetupRowBuilder(
            page: page, width: rowWidth, titleWidth: fittedTitleWidth, appearance: appearance, contrast: contrast, appIcon: appIcon, host: self)
        let built = builder.rows(primary: trailingButton, leading: leadingButton)
        deviceGrantScrollHint = !showsDeviceCode && built.contains { $0.kind == .qrCode }
            ? SetupText.plain(SetupCopy.deviceGrantScrollHint, font: SetupText.fieldLineFont, colour: .metaText, alignment: .center)
            : nil
        install(built, retaining: leadingButton.map { [$0.plateView] } ?? [])
        availableMethods.removeAll()
        if let focused, let focusedIndex, !keyViewOrder.contains(where: { $0 === focused }) {
            actionFocusIndex = focusedIndex
        } else if !keepsActionFocus {
            actionFocusIndex = nil
        }
        for (id, box) in boxes {
            box.look = look(of: id)
        }
        regionSelectView?.select.look = selectLook
        regionSelectView?.select.contrast = contrast
        if marksLayout {
            needsLayout = true
        }
        applyColours()
    }

    /// The primary for `button`: Slack's aubergine button under the fields, the window's default button. While a request
    /// of the page runs it stays aubergine: with the spinner when the request is its own, held otherwise.
    private func primaryButton(_ button: SetupFooterButton) -> SetupPrimaryButton {
        let view: SetupPrimaryButton
        if trailingAction == button.action, let trailingButton {
            view = trailingButton
            view.show(title: button.title, contrast: contrast, motion: motion)
        } else {
            view = SetupPrimaryButton(title: button.title, contrast: contrast, motion: motion)
        }
        trailingAction = button.action
        view.configurePlacement(page.layout)
        view.activity = button.isRunning ? .running : page.isBusy ? .held : .idle
        view.isEnabled = button.isEnabled && view.activity == .idle
        bind(view, to: button.action)
        return view
    }

    /// The leading button for `button`: Slack's quiet text button, which Escape presses, in Slack's 18 pt "Skip this
    /// step" on an onboarding step.
    private func quietButton(_ button: SetupFooterButton) -> SetupQuietButton {
        let font = switch page.layout {
        case .step: SetupText.stepSkipFont
        case .sheet: SetupText.sheetButtonFont
        case .centred: SetupText.quietButtonFont
        }
        let view: SetupQuietButton
        if leadingAction == button.action, let leadingButton {
            view = leadingButton
            view.show(title: button.title, font: font, contrast: contrast)
        } else {
            view = SetupQuietButton(title: button.title, font: font, contrast: contrast)
        }
        leadingAction = button.action
        view.isEnabled = button.isEnabled
        bind(view, to: button.action)
        return view
    }

    /// Keeps a method button for the same action when an edit or a provider image refresh changes its face.
    func methodButton(
        _ method: SetupMethod, titleSize: CGFloat, width: CGFloat, cornerRadius: CGFloat = SetupMethodButton.radius,
        edgeLine: CGFloat = SetupMethodButton.edgeWidth
    ) -> SetupMethodButton {
        let view: SetupMethodButton
        if let index = availableMethods.firstIndex(where: { $0.method.action == method.action }) {
            view = availableMethods.remove(at: index)
            view.show(method: method, contrast: contrast, titleSize: titleSize, width: width, cornerRadius: cornerRadius, edgeLine: edgeLine)
        } else {
            view = SetupMethodButton(method: method, contrast: contrast, titleSize: titleSize, width: width, cornerRadius: cornerRadius, edgeLine: edgeLine)
        }
        view.isEnabled = !page.isBusy
        bind(view, to: method.action)
        return view
    }

    /// The page's controls in reading order (top to bottom, each row's from its leading end), the order Tab follows.
    package var keyViewOrder: [NSView] {
        rows.flatMap(\.views).flatMap(Self.controls(in:))
    }

    /// The controls in `view`, depth first: a control is one stop, a container's controls follow in its order.
    private static func controls(in view: NSView) -> [NSView] {
        if view is SetupLabel {
            return []
        }
        if view is NSControl {
            return [view]
        }
        return view.subviews.flatMap(controls(in:))
    }

    /// Moves the focus from `control` to the next control of the page in reading order (the previous one when
    /// `forward` is false), round from the last to the first, and says whether it moved. The page walks its own order
    /// instead of the window's key-view loop: the main window does not recalculate its loop and the page's fields are
    /// made after it is on screen, so they are in no loop. With Keyboard Navigation off the buttons cannot become key,
    /// so Tab moves between the text fields only (3.22.5).
    @discardableResult
    package func moveFocus(from control: NSView, forward: Bool) -> Bool {
        let buttons = keyboardNavigation()
        let order = keyViewOrder.filter { $0 === control || Self.takesTab($0, buttons: buttons) }
        guard let window = hostWindow, let index = order.firstIndex(where: { $0 === control }), order.count > 1 else {
            return false
        }
        let next = order[(index + (forward ? 1 : order.count - 1)) % order.count]
        guard window.makeFirstResponder(next) else {
            return false
        }
        reveal(next)
        return true
    }

    /// Whether Tab stops at `view`: an enabled, shown, editable text field, or, when `buttons` says Keyboard Navigation is
    /// on, another enabled, shown control that accepts the focus.
    private static func takesTab(_ view: NSView, buttons: Bool) -> Bool {
        guard !view.isHiddenOrHasHiddenAncestor, (view as? NSControl)?.isEnabled != false else {
            return false
        }
        if let field = view as? NSTextField {
            return field.isEditable
        }
        return buttons && view.acceptsFirstResponder
    }

    /// Tab and Shift-Tab on a button of the page move to the next or previous control of the page; other keys go on.
    override package func keyDown(with event: NSEvent) {
        if let key = event.charactersIgnoringModifiers?.unicodeScalars.first, key == "\t" || key == "\u{19}",
            let control = hostWindow?.firstResponder as? NSView, control.isDescendant(of: self),
            moveFocus(from: control, forward: key == "\t" && !event.modifierFlags.contains(.shift))
        {
            return
        }
        super.keyDown(with: event)
    }

    /// How the box of field `id` is drawn: refused while the page refuses it, focused while it is being edited.
    private func look(of id: SetupFieldID) -> SetupFieldBox.Look {
        if page.refusedField == id {
            return .refused
        }
        guard let field = fields[id], let editor = field.currentEditor(), hostWindow?.firstResponder === editor else {
            return .rest
        }
        return .focused
    }

    /// How the region select is drawn: focused while its pop-up has the keyboard focus.
    private var selectLook: SetupFieldBox.Look {
        guard let popUp = regionSelectView?.select.popUp, hostWindow?.firstResponder === popUp else {
            return .rest
        }
        return .focused
    }

    /// Draws each box's focus as the window's first responder changes.
    private func updateLooks() {
        for (id, box) in boxes {
            box.look = look(of: id)
        }
        regionSelectView?.select.look = selectLook
    }

    /// Forwards a native page action to the host.
    private func activate(_ action: SetupAction) {
        onAction(action)
    }

    /// The present controls for each setup action. A page rebuild discards the old controls.
    private var shortcutControls: [String: [NSControl]] = [:]

    /// The current page's alternate method menu items.
    private var shortcutMenuItems: [String: [NSMenuItem]] = [:]

    /// Makes this page's current controls available under their configured shortcuts.
    private func installShortcuts(in dispatcher: ShortcutDispatcher) {
        for command in SearchCallFileShortcuts.setupCommands {
            dispatcher.register(command, isInScope: { [weak self] in
                self?.hostWindow != nil && self?.isHiddenOrHasHiddenAncestor == false
            }, isEnabled: { [weak self] in
                self?.shortcutAction(command.id) != nil
            }, perform: { [weak self] in
                self?.shortcutAction(command.id)?()
            })
        }
    }

    /// Finds the same enabled control a pointer or VoiceOver would activate, choosing by keyboard focus when needed.
    private func shortcutAction(_ id: String) -> (() -> Void)? {
        if id == "setup.chooseRegion", let popUp = regionSelectView?.select.popUp,
            popUp.isEnabled, popUp.isDescendant(of: self), !popUp.isHiddenOrHasHiddenAncestor
        {
            return { popUp.performClick(nil) }
        }
        let controls = (shortcutControls[id] ?? []).filter {
            $0.isEnabled && $0.isDescendant(of: self) && !$0.isHiddenOrHasHiddenAncestor
        }
        let chosen = controls.first(where: { $0 === hostWindow?.firstResponder }) ?? (controls.count == 1 ? controls.first : nil)
        if let chosen, let action = chosen.action {
            return { _ = chosen.sendAction(action, to: chosen.target) }
        }
        let menuItems = (shortcutMenuItems[id] ?? []).filter { $0.isEnabled && !$0.isHidden }
        if controls.isEmpty, menuItems.count == 1, let item = menuItems.first, let action = item.action, !page.isBusy {
            return { _ = NSApplication.shared.sendAction(action, to: item.target, from: item) }
        }
        return nil
    }

    /// Makes `control` perform `action`.
    func bind(_ control: NSControl, to action: SetupAction) {
        shortcutControls[action.shortcutID, default: []].append(control)
        let target = ClosureButtonTarget { [weak self] in
            self?.activate(action)
        }
        targets.append(target)
        control.target = target
        control.action = #selector(ClosureButtonTarget.run(_:))
    }

    /// Makes `button` pop `menu` up under itself.
    func bindMenu(_ button: NSButton, menu: NSMenu) {
        shortcutControls["setup.otherOptions", default: []].append(button)
        let target = ClosureButtonTarget { [weak self, weak button] in
            guard let button else {
                return
            }
            self?.showOptionKeys(in: menu)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + SetupInlineRows.menuClearance), in: button)
        }
        targets.append(target)
        button.target = target
        button.action = #selector(ClosureButtonTarget.run(_:))
    }

    /// Shows the keyboard assignments for the current sign-in options.
    private func showOptionKeys(in menu: NSMenu) {
        let visible = Set(menu.items.map(ObjectIdentifier.init))
        for command in SearchCallFileShortcuts.setupCommands {
            for item in shortcutMenuItems[command.id] ?? [] where visible.contains(ObjectIdentifier(item)) {
                ShortcutBindings.shared.showKey(for: command, in: item)
            }
        }
    }

    /// Makes `item` perform `action`.
    func bind(_ item: NSMenuItem, to action: SetupAction) {
        shortcutMenuItems[action.shortcutID, default: []].append(item)
        let target = ClosureButtonTarget { [weak self] in
            self?.activate(action)
        }
        targets.append(target)
        item.target = target
        item.action = #selector(ClosureButtonTarget.run(_:))
    }

    /// The region select showing `region`, made once and kept so its menu of every region is built once and the pop-up
    /// keeps its focus across page changes (DESIGN 3.22.2): each country by name, sorted, with "Choose a Country or
    /// Region" over them while none is chosen. Choosing one asks for `.chooseRegion`.
    func regionSelect(showing region: PhoneRegion?) -> SetupSelectBox {
        let select = regionSelectView?.select ?? makeRegionSelect()
        SetupRegions.select(region, in: select.popUp)
        select.needsLayout = true
        return select
    }

    /// The region select, its pop-up's menu and its target.
    private func makeRegionSelect() -> SetupSelectBox {
        let popUp = SetupRegionPopUp()
        popUp.keyboardNavigation = { [weak self] in self?.keyboardNavigation() ?? NSApp.isFullKeyboardAccessEnabled }
        for (code, name) in SetupRegions.all() {
            popUp.addItem(withTitle: name)
            popUp.lastItem?.representedObject = code
        }
        popUp.setVoiceOverLabel(SetupCopy.regionLabel)
        popUp.cell?.setAccessibilityLabel(SetupCopy.regionLabel)
        let target = ClosureButtonTarget { [weak self, weak popUp] in
            guard let code = popUp?.selectedItem?.representedObject as? String, let region = PhoneRegion(code: code) else {
                return
            }
            self?.onAction(.chooseRegion(region))
        }
        popUp.target = target
        popUp.action = #selector(ClosureButtonTarget.run(_:))
        let select = SetupSelectBox(popUp: popUp)
        select.contrast = contrast
        regionSelectView = (select, target)
        return select
    }

    /// The text field `field` stands for, made once and kept so its text survives page changes.
    func textField(for field: SetupField) -> NSTextField {
        if let existing = fields[field.id] {
            return existing
        }
        let view: NSTextField
        if field.kind == .secure {
            let secure = SetupSecureInput()
            if let limit = field.limit {
                let id = field.id
                secure.entryLimit = EntryLimit(characters: limit) { [weak self] refused in
                    self?.onRefused(id, refused)
                }
            }
            view = secure
        } else {
            view = SetupTextInput()
        }
        view.isEditable = true
        view.isSelectable = true
        view.usesSingleLineMode = true
        view.cell?.isScrollable = true
        view.cell?.wraps = false
        view.delegate = self
        fields[field.id] = view
        return view
    }

    /// The Slack box around the text field `field` stands for, made with it and kept with it.
    func fieldBox(for field: SetupField) -> SetupFieldBox {
        if let existing = boxes[field.id] {
            return existing
        }
        let box = SetupFieldBox(field: textField(for: field))
        box.contrast = contrast
        boxes[field.id] = box
        return box
    }

    /// The disclosure stays focused as its square is added or removed from the scrollable column.
    func codeDisclosure(for plate: DeviceGrantCodeView) -> ContentButton {
        let title = showsDeviceCode ? "Hide QR Code" : "Show QR Code"
        let button = deviceCodeButton ?? ContentButton(title: title, style: .outlined)
        deviceCodeButton = button
        deviceCodePlate = plate
        button.title = title
        button.setVoiceOverLabel(title)
        let target = ClosureButtonTarget { [weak self] in
            guard let self else { return }
            showsDeviceCode.toggle()
            revealsDeviceCode = showsDeviceCode
            rebuild()
            layoutSubtreeIfNeeded()
        }
        targets.append(target)
        button.target = target
        button.action = #selector(ClosureButtonTarget.run(_:))
        return button
    }

    // MARK: Layout

    /// Frames the column from the page's top, in the scroll view when it overflows the page, which then opens at its top;
    /// rebuilds the rows first when the page's width changed the column's.
    override package func layout() {
        super.layout()
        if fittedColumnWidth != rowWidth || fittedTitleWidth != builtTitleWidth {
            rebuild(marksLayout: false)
        }
        var editing: (field: NSTextField, selection: NSRange)?
        layoutRows(
            willMoveColumn: { editing = editingField() },
            didMoveColumn: { scrolling in
                scrollsToTop = scrolling
                restoreEditing(editing)
            })
        focusIfPending()
        if scrollsToTop {
            scrollsToTop = false
            scrollToTop()
        }
        if revealsDeviceCode, let deviceCodePlate {
            revealsDeviceCode = false
            reveal(deviceCodePlate)
        }
        returnFocusIfPending()
        focusReplacementAction()
        updateLooks()
        shakeIfPending()
    }

    /// Shakes the refused field's box (3.22.12): three swings of 6 pt each way over 0.3 s, as an additive `position`
    /// animation on the box's layer, only without Reduce Motion and only in a window.
    private func shakeIfPending() {
        guard let id = shakesField, hostWindow != nil else {
            return
        }
        shakesField = nil
        guard motion == .standard, page.refusedField == id, let field = boxes[id] else {
            return
        }
        SetupPageTransition.shake(field)
    }

    /// The key of the shake's animation.
    package static let shakeKey = SetupPageTransition.shakeKey

    /// Gives the focus back after a busy state or with a new refusal of input, when it is on the page or nowhere (a
    /// disabled field leaves it on the window): the refused field takes it with its text selected; otherwise the field
    /// edited before the busy state takes it with its selection; otherwise, with the focus nowhere, the page's first
    /// empty field or method button does.
    private func returnFocusIfPending() {
        guard returnsFocus, let hostWindow else {
            return
        }
        returnsFocus = false
        let edited = editedBeforeBusy
        editedBeforeBusy = nil
        let responder = hostWindow.firstResponder
        let nowhere = responder == nil || responder === hostWindow
        guard nowhere || (responder as? NSView)?.isDescendant(of: self) == true else {
            return
        }
        if let id = page.refusedField, let view = field(id), view.isEnabled {
            if view.currentEditor() == nil {
                hostWindow.makeFirstResponder(view)
            }
            view.currentEditor()?.selectAll(nil)
            revealRefusal(for: id)
        } else if let edited, let view = field(edited.id), view.isEnabled {
            if view.currentEditor() == nil {
                hostWindow.makeFirstResponder(view)
            }
            let length = (view.stringValue as NSString).length
            let location = min(edited.selection.location, length)
            view.currentEditor()?.selectedRange = NSRange(location: location, length: min(edited.selection.length, length - location))
        } else if nowhere, let target = initialFocus {
            hostWindow.makeFirstResponder(target)
        }
    }

    /// Keeps a refused credential's label, field and explanation visible above the pinned footer.
    private func revealRefusal(for id: SetupFieldID) {
        guard let box = boxes[id], let index = rows.firstIndex(where: { $0.views.contains(box) }) else { return }
        let explanation = rows.dropFirst(index + 1).prefix(while: { !$0.kind.isInput }).first { $0.kind == .fieldLine }
        reveal(box, including: rows[index].views + (explanation?.views ?? []))
    }

    /// After a same-page removal, hands focus to the next available control, or the last one if nothing follows.
    private func focusReplacementAction() {
        guard let index = actionFocusIndex, let hostWindow else {
            return
        }
        actionFocusIndex = nil
        guard hostWindow.firstResponder == nil || hostWindow.firstResponder === hostWindow else {
            return
        }
        let order = keyViewOrder
        let buttons = keyboardNavigation()
        let next = order.dropFirst(index).first { Self.takesTab($0, buttons: buttons) }
        let previous = order.prefix(index).last { Self.takesTab($0, buttons: buttons) }
        if let target = next ?? previous {
            hostWindow.makeFirstResponder(target)
        }
    }

    /// Moves focus to the page's first empty field or method button when a new page asked for it and the window is on
    /// screen; a window not shown yet keeps the request for when it is (`SetupWindowController.showWindow(_:)`, or the
    /// next layout after the window appears).
    package func focusIfPending() {
        guard focusesPage, let hostWindow, hostWindow.isVisible else {
            return
        }
        focusesPage = false
        focusPage(in: hostWindow)
        scrollToTop()
    }

    /// Keeps the window the page goes into, for focus, and follows its first responder so the box being edited draws
    /// its focus.
    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        hostWindow = newWindow
        if let window = newWindow as? any ShortcutWindowDispatching {
            installShortcuts(in: window.shortcuts)
        }
        responderObservation = newWindow?.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.updateLooks()
            }
        }
    }

    /// The field being edited and its selection, with what was typed committed to the field, before the column moves.
    private func editingField() -> (field: NSTextField, selection: NSRange)? {
        guard let editor = hostWindow?.firstResponder as? NSText, let field = fields.values.first(where: { $0.currentEditor() === editor }) else {
            return nil
        }
        let selection = editor.selectedRange
        field.validateEditing()
        return (field, selection)
    }

    /// Puts the editing of a field the column's move ended back, with its selection.
    private func restoreEditing(_ editing: (field: NSTextField, selection: NSRange)?) {
        guard let editing, let hostWindow, editing.field.isDescendant(of: self), editing.field.currentEditor() == nil else {
            return
        }
        hostWindow.makeFirstResponder(editing.field)
        editing.field.currentEditor()?.selectedRange = editing.selection
    }

    /// Moves focus to the page's first empty field or method button (DESIGN 3.22.1) when the focus is on the page or
    /// nowhere, so a page change never takes it from another part of the window.
    private func focusPage(in window: NSWindow) {
        guard let target = initialFocus else {
            return
        }
        let responder = window.firstResponder
        let onPage = responder == nil || responder === window || (responder as? NSView)?.isDescendant(of: self) == true
        let editingTarget = (target as? NSTextField)?.currentEditor() != nil
        guard onPage, responder !== target, !editingTarget else {
            return
        }
        window.makeFirstResponder(target)
    }

    // MARK: Colours

    /// Re-resolves the page's fills in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The page's `cardBackground` and every registered fill in the current appearance.
    private func applyColours() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        let background = FabricColor.resolved(.cardBackground, in: appearance).color
        applySurface(background: background)
    }
}

extension SetupPageView: NSTextFieldDelegate {
    /// Reports each edit of a field.
    package func controlTextDidChange(_ notification: Notification) {
        guard let view = notification.object as? NSTextField, let id = fields.first(where: { $0.value === view })?.key else {
            return
        }
        boxes[id]?.needsLayout = true
        onEdit(id, view.stringValue)
    }

    /// Tab and Shift-Tab in a field move to the page's next or previous control (`moveFocus(from:forward:)`).
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertTab(_:)): moveFocus(from: control, forward: true)
        case #selector(NSResponder.insertBacktab(_:)): moveFocus(from: control, forward: false)
        default: false
        }
    }
}

/// The application-facing setup label and its kit-owned drawing.
package final class SetupLabel: SetupFormLabel {
    /// Creates a passive label of the page's attributed text.
    init(_ text: NSAttributedString, lines: Int = 0) {
        super.init(text: text, lines: lines)
    }

    /// Setup labels require presentation text.
    package required init?(coder: NSCoder) { nil }

    /// The ink inset in the one- or two-line setup label.
    var textInset: CGFloat { inkInset }

    /// The width before wrapping.
    var fittingWidth: CGFloat { unwrappedWidth }

    /// The measured height for the fitted setup column.
    func height(forWidth width: CGFloat) -> CGFloat { height(forColumnWidth: width) }
}

extension SetupLayout {
    /// Projects the page's layout choice onto the kit's measured arrangement.
    fileprivate var arrangement: SetupPageArrangement {
        switch self {
        case .centred: .centred
        case .step: .step
        case .sheet: .sheet
        }
    }
}
