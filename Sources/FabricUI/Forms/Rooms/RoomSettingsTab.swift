package import AppKit
package import FabricCore
package import FabricComponents
internal import FabricPresentation
internal import FabricStrings
internal import FabricAccount
internal import FabricRuntime
package import FabricSync
package import Foundation

/// One row of a Settings tab card (DESIGN.md 3.13.2's row forms, as 3.18.1 uses them), drawn as the About tab draws
/// its rows and as Slack's channel details Settings tab draws its own (`channel-header/043`).
@MainActor
enum SettingsRow {
    /// A label row: a 15 pt Bold label over a 15 pt value (`metaText` for a placeholder) on 22 pt lines, an optional 13 pt
    /// line under it, a leading glyph before the value (a room's `#` or padlock), and a trailing link ("Edit", "Copy")
    /// on the label's line.
    case label(label: String, value: String, placeholder: Bool, line: String?, glyph: DetailsValueGlyph?, link: (String, Selector)?, monospaced: Bool)
    /// A compact policy label and trailing role, with details for a combined value.
    case pair(label: String, value: String, explanation: String?)
    /// A heading with the single edit action for its card.
    case heading(title: String, action: Selector?)
    /// A checkbox row, as Slack's "Channel member suggestions": the title in 15 pt Bold, then the checkbox and its
    /// sentence in 15 pt.
    case toggle(title: String, line: String, isOn: Bool, action: Selector?)
    /// An action row, as Slack's "Change to a public channel": an optional 17 pt leading symbol and the title in 15 pt
    /// Bold `bodyText`, 54 pt tall.
    case action(symbol: SymbolName?, title: String, action: Selector)
    /// A person row of a list inside a card (3.18.8's Banned People): a 28 pt avatar, the name in 14 pt Semibold, its
    /// lines in 12.5 pt `metaText`, and an optional outlined button at the trailing end, which a right-click's menu and
    /// VoiceOver's action of the same name press too.
    case person(SettingsPersonRow)
    /// A line of text alone in 14 pt `metaText`, as a list that holds nothing says so ("No one is banned.").
    case note(String)
    /// A pending or refused section's feedback and its available action.
    case status(NSView)
}

/// One person row of a Settings card's list.
struct SettingsPersonRow {
    /// The person's user ID, which picks their default avatar.
    let user: String
    /// The name shown.
    let name: UserText
    /// The lines under the name, each in `metaText`.
    let lines: [String]
    /// What VoiceOver reads for the row.
    let spoken: String
    /// The trailing button's title and action, when the person may be acted on.
    let button: (title: String, action: Selector)?
    /// The pending action sentence, when the row is waiting for its write.
    let progress: String?
    /// The role pill, in a compact Settings Roles row.
    let role: String?
    /// The account whose local room state names the person.
    let avatars: (any RoomAvatarImages)?
    /// The room that the row describes.
    let room: RoomId?

    /// A row of its parts.
    init(
        user: String, name: UserText, lines: [String], spoken: String, button: (title: String, action: Selector)?,
        avatars: (any RoomAvatarImages)? = nil, room: RoomId? = nil, progress: String? = nil, role: String? = nil
    ) {
        self.user = user
        self.name = name
        self.lines = lines
        self.spoken = spoken
        self.button = button
        self.avatars = avatars
        self.room = room
        self.progress = progress
        self.role = role
    }
}

/// The native member exposed for accessibility and moderation actions.
package typealias SettingsPersonRowView = RoomSettingsMemberView

/// Resolves a member's live picture, descriptive text and available actions for the card.
extension SettingsPersonRow {
    /// Supplies the member's content to the same card that measures ordinary settings.
    @MainActor fileprivate func entry(target: AnyObject?) -> RoomSettingsCardLayout.Entry {
        let button = self.button.map { FormKit.button($0.title, style: .outlined) }
        let variant: AppKitSettingsPersonLayout.Variant = role == nil ? .moderation : .role
        let avatar = AvatarView(side: variant.portraitSide, surface: .card)
        avatar.translatesAutoresizingMaskIntoConstraints = false
        if let user = try? UserId(self.user) {
            avatar.show(person: user, in: room, from: avatars)
        }
        let name = FormKit.label(
            self.name.revealForDisplay(), font: FabricFont.font(size: variant.titleSize, weight: .semibold, design: .standard), ink: .bodyText)
        let lines = self.lines.map { line in
            PersonDetailLine(line, font: FabricFont.font(size: variant.detailSize, weight: .regular, design: .standard), lines: variant.detailLines)
        }
        let text = FormKit.column([name] + lines, spacing: variant.detailGap)
        if let button, let action = self.button?.action {
            button.target = target
            button.action = action
            // The button acts on the room for others to see, and refuses a click that only brings Fabric forward.
            button.refusesFirstClick = true
        }
        let badge = role.map { role in
            let font = FabricFont.font(size: AppKitSettingsPersonLayout.roleFontSize, weight: .semibold, design: .standard)
            return AppKitSettingsPersonLayout.roleBadge(role, font: font) { native in
                let appearance = DesignAppearance(native)
                return CountBadgeColours(
                    fill: FabricColor.resolved(.rowHover, in: appearance).color, ink: FabricColor.resolved(.metaText, in: appearance).color)
            }
        }
        let status = progress.map { sentence in
            let words = FormKit.label(sentence, font: FormKit.metaFont, ink: .metaText)
            return AppKitFormLayout.submissionProgress(indicator: SlackSpinnerView(), sentence: words)
        }
        badge?.hideTreeFromVoiceOver()
        status?.hideTreeFromVoiceOver()
        avatar.hideFromVoiceOver()
        text.hideTreeFromVoiceOver()
        return .person(
            user: user, variant: variant, portrait: avatar, words: text, button: button, badge: badge, status: status,
            spoken: [spoken, progress].compactMap { $0 }.joined(separator: ", "))
    }
}

/// A content card of the Settings tab ([C67]), as the About tab's cards: `cardBackground`, radius 9, a 1 pt `hairline`
/// edge, rows with 20 pt side insets and hairlines across the card between them; a read-only card ends with "Only admins
/// can change this.".
package final class SettingsCardView: FormSurfaceView {
    /// The card holding `rows`, sending its controls' actions to `target`, read-only or not.
    static func make(rows: [SettingsRow], target: AnyObject?, readOnly: Bool) -> SettingsCardView {
        SettingsCardView(entries: rows.map { Self.entry(of: $0, target: target) }, readOnly: readOnly)
    }

    /// The card's one hover: the row with an action under the pointer, lit whole as Slack's.
    private let hover = HoverTracker<Int>(container: .detailsCard, clock: TimeSourceInstantClock(.system))
    /// The pointing hand over the hovered row.
    private let cursor = PointerCursor()
    /// The rows a click presses whole.
    private var actionRows: [RoomSettingsRowView] = []
    /// The clip view's scrolling, followed so a row moving under a still pointer takes the hover.
    private var scrolling: NotificationObservation?
    /// The clip view followed.
    private weak var clip: NSClipView?

    /// Fits the section's entries with their own action targets.
    init(entries: [RoomSettingsCardLayout.Entry], readOnly: Bool) {
        super.init(fill: .cardBackground, edge: .hairline, radius: DetailsMetrics.cardRadius)
        let note = readOnly ? FormKit.label(FormsCopy.onlyAdmins, font: DetailsType.meta, ink: .metaText) : nil
        RoomSettingsCardLayout.install(in: self, rows: entries, note: note) { native, state in
            let appearance = DesignAppearance(native)
            return switch state {
            case .rest: nil
            case .hovered: FabricColor.resolved(.detailsRowHover, in: appearance).color
            case .pressed: ContentButtonLook.fill(of: .plain, in: .pressed, appearance: appearance)
            }
        }
        actionRows = Self.rows(in: self).filter { $0.rowAction != nil }
        hover.element = { [weak self] point in self?.row(at: point) }
        hover.elementKind = { $0 == nil ? .none : .row }
        hover.changed = { [weak self] old, new in self?.showHover(from: old, to: new) }
        hover.install(on: self)
    }

    /// Every settings row inside `view`.
    private static func rows(in view: NSView) -> [RoomSettingsRowView] {
        view.subviews.flatMap { ($0 as? RoomSettingsRowView).map { [$0] } ?? rows(in: $0) }
    }

    /// The row with an action a click at `point` (window coordinates) would reach.
    private func row(at point: CGPoint) -> Int? {
        guard case .view(let hit) = windowHit(at: point) else { return nil }
        return actionRows.firstIndex { hit.isDescendant(of: $0) }
    }

    /// Moves the row look and the hand from `old` to `new`.
    private func showHover(from old: Int?, to new: Int?) {
        if let old, actionRows.indices.contains(old) { actionRows[old].showRowHover(false) }
        if let new, actionRows.indices.contains(new) {
            actionRows[new].showRowHover(true)
            cursor.follow(.pointingHand)
        } else {
            cursor.leave()
        }
    }

    /// The tracker's area follows the card's visible bounds.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        hover.install(on: self)
    }

    /// The hover follows the clip view the card scrolls in.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let clip = enclosingScrollView?.contentView
        guard clip !== self.clip || (clip != nil && scrolling == nil) else { return }
        self.clip = clip
        scrolling = nil
        guard let clip else { return }
        clip.postsBoundsChangedNotifications = true
        scrolling = NotificationObservation(center: .default, names: [NSView.boundsDidChangeNotification], object: clip, delivery: .duringPost) {
            [weak self] in self?.hover.recompute(.scroll)
        }
    }

    /// Cards are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// `label` on Slack's line pitch for its font (`DetailsType.pitch(of:)`): 22 pt lines for 15 pt text, 18 pt for 13 pt,
    /// as Slack wraps a setting's sentence.
    private static func lined(_ label: NSTextField) -> NSTextField {
        let ink = label.textColor
        DetailsType.setLined(label, label.stringValue)
        label.textColor = ink
        return label
    }

    /// Projects the current room settings into rows and attaches the actions allowed by the caller.
    static func entry(of row: SettingsRow, target: AnyObject?, reach: FirstClickReach = .onlyHere) -> RoomSettingsCardLayout.Entry {
        let content: RoomSettingsRowContent
        var linkButton: LinkButton?
        switch row {
        case .label(let label, let value, let placeholder, let line, let glyph, let link, let monospaced):
            let title = FormKit.label(label, font: FabricFont.font(.prefsLabel), ink: .bodyText)
            let valueFont = monospaced ? FabricFont.font(size: 13, weight: .regular, design: .monospaced) : FabricFont.font(.prefsBody)
            let shown = lined(FormKit.label(value, font: valueFont, ink: placeholder ? .metaText : .bodyText, lines: 3))
            var valueLine: NSView = shown
            if let glyph, !placeholder {
                let mark: NSView
                switch glyph {
                case .number:
                    mark = FormKit.label("#", font: DetailsType.row, ink: .bodyText)
                case .lock:
                    mark = RoomSettingsCardLayout.image(DetailsGlyphs.filledLock(height: DetailsGlyphMetrics.valueLock), ink: FabricColor.color(.bodyText))
                }
                valueLine = FormKit.row([mark, shown], spacing: RoomSettingsCardLayout.valueMarkGap)
            }
            if let (title, action) = link {
                let button = LinkButton(title: title)
                button.target = target
                button.action = action
                linkButton = button
            }
            content = .value(
                title: title, value: valueLine, help: line.map { lined(FormKit.label($0, font: DetailsType.meta, ink: .metaText, lines: 2)) },
                action: linkButton, summary: [label, value, line].compactMap { $0 }.joined(separator: ", ")
            )
        case .pair(let label, let value, let explanation):
            let font = FabricFont.font(size: AppKitSettingsValueLayout.fontSize, weight: .regular, design: .standard)
            let title = FormKit.label(label, font: font, ink: .bodyText)
            title.lineBreakMode = .byTruncatingTail
            let role = FormKit.label(value, font: font, ink: .metaText)
            content = .pair(title: title, value: role, summary: [label, value, explanation].compactMap { $0 }.joined(separator: ", "), help: explanation)
        case .heading(let label, let action):
            let title = FormKit.label(label, font: DetailsType.label, ink: .bodyText)
            title.setVoiceOverHeading()
            linkButton = action.map { selector in
                let button = LinkButton(title: FormsCopy.edit, size: AppKitSettingsValueLayout.fontSize, weight: .bold)
                button.target = target
                button.action = selector
                return button
            }
            content = .heading(title: title, action: linkButton)
        case .toggle(let title, let line, let isOn, let action):
            let name = FormKit.label(title, font: DetailsType.label, ink: .bodyText)
            let sentence = lined(FormKit.label(line, font: DetailsType.row, ink: .bodyText, lines: 3))
            let box = DetailsCheckbox(isOn: isOn, label: title)
            box.translatesAutoresizingMaskIntoConstraints = false
            box.target = target
            box.action = action
            box.isEnabled = action != nil
            box.setAccessibilityHelp(line)
            content = .toggle(
                title: name, sentence: sentence, checkbox: box, capCentre: DetailsType.capCentreAboveBaseline(for: DetailsType.row)
            )
        case .action(let symbol, let title, let action):
            let button = LinkButton(title: title, size: LinkButtonPresentation.settingsActionSize, ink: .bodyText)
            button.target = target
            button.action = action
            let glyph = symbol.map { FormKit.symbol($0, size: RoomSettingsCardLayout.actionMarkSize, ink: .bodyText) }
            content = .action(button: button, glyph: glyph)
            linkButton = button
        case .person(let person):
            return person.entry(target: target)
        case .note(let text):
            content = .note(FormKit.label(
                text, font: FabricFont.font(size: RoomSettingsCardLayout.noteSize, weight: .regular, design: .standard),
                ink: .metaText, lines: 2
            ))
        case .status(let status):
            content = .status(status)
        }
        linkButton?.refusesFirstClick = reach == .others
        return .setting(content)
    }
}

/// A text link drawn as Slack's "Edit": 13 pt Bold in `link`, no bezel; an action row's words in another ink. It shows
/// the pointing hand where a click reaches it (`PointerHand`) and tells its row its hover (`PointerHover`, only where a
/// click would reach it) and press, which the row shows as its tint (`onLook`).
package final class LinkButton: NSButton, PointerHoverable, RoomSettingsRowAction {
    /// Whether the link changes the room for other people at once (Unblock), so a click that only brings Fabric forward
    /// does not press it (`FirstClick.swift`); a link that opens a question or a sheet takes that click.
    package var refusesFirstClick = false
    /// The hover: only where the pointer is over the link and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where a click on the link acts.
    package let pointerHand = PointerHand()
    /// The shared title and native interaction appearance.
    private let presentation: LinkButtonPresentation
    /// Whether the pointer reaches the native action.
    package var isHovered: Bool { presentation.isHovered }
    /// Whether the native button is tracking a press.
    package var isPressed: Bool { presentation.isPressed }
    /// Hears each change of the link's state, which its row shows.
    package var onLook: (ButtonFaceState) -> Void = { _ in }

    /// A link reading `title`.
    package init(title: String, size: CGFloat = LinkButtonPresentation.settingsEditSize, weight: FontWeight = .bold, ink: ColourRole = .link) {
        presentation = LinkButtonPresentation(
            font: FabricFont.font(size: size, weight: weight, design: .standard),
            showsUnderlineAtRest: false, role: .roomSettings, ink: { FabricColor.color(ink) }
        )
        super.init(frame: .zero)
        presentation.underlinesOnHover = ink == .link
        presentation.install(on: self, title: title)
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// Links are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Press takes precedence when both the pointer and native highlight are active.
    private var faceState: ButtonFaceState {
        isPressed ? .pressed : isHovered ? .hovered : .rest
    }

    /// Follows the pointer hover and updates the enclosing row.
    package func pointerHoverChanged(_ hovered: Bool) {
        let previous = faceState
        presentation.setHovered(hovered, on: self)
        if faceState != previous { onLook(faceState) }
    }

    /// The row shows its own fill; Slack's Edit keeps its look while only the row is hovered.
    package func showRowHover(_ on: Bool) {}

    /// Keeps native button tracking, including release outside the action.
    override package func highlight(_ flag: Bool) {
        super.highlight(flag)
        let previous = faceState
        presentation.setNativePress(flag, on: self)
        if faceState != previous { onLook(faceState) }
    }
}

/// The words of the Settings tab's values.
nonisolated package enum SettingsWords {
    /// The label of `rule` as 3.17.2's table words it, the rule's own text for one Fabric does not know.
    package static func joinRule(_ rule: RoomJoinRule) -> String {
        switch rule {
        case .invite: FormsCopy.joinRuleLabel(.invite, space: nil)
        case .publicRoom: FormsCopy.joinRuleLabel(.public, space: nil)
        case .knock: FormsCopy.joinRuleLabel(.knock, space: nil)
        case .restricted: FormsCopy.joinRuleLabel(.restricted, space: nil)
        case .knockRestricted: FormsCopy.joinRuleLabel(.knockRestricted, space: nil)
        case .unrecognised(let text): text
        }
    }

    /// The line under `rule`.
    package static func joinRuleLine(_ rule: RoomJoinRule) -> String? {
        switch rule {
        case .invite: FormsCopy.joinRuleLine(.invite, space: nil)
        case .publicRoom: FormsCopy.joinRuleLine(.public, space: nil)
        case .knock: "\(FormsCopy.joinRuleLine(.knock, space: nil)) \(FormsCopy.requestsLine)"
        case .restricted: FormsCopy.joinRuleLine(.restricted, space: nil)
        case .knockRestricted: "\(FormsCopy.joinRuleLine(.knockRestricted, space: nil)) \(FormsCopy.requestsLine)"
        case .unrecognised: nil
        }
    }

    /// What new members can read, as 3.18.5 words it.
    package static func history(_ history: RoomHistory) -> String {
        RoomCopy.history(history)
    }

    /// The footer of `history` in an encrypted room or not (3.18.5); nil where it has none.
    package static func historyFooter(_ history: RoomHistory, encrypted: Bool) -> String? {
        switch (history, encrypted) {
        case (.shared, true), (.worldReadable, true): "Encrypted messages sent with this setting may be shared with people invited later."
        case (.joined, _): "New members can't read messages sent before they joined."
        case (.invited, _): "New members can't read messages sent before they were invited."
        case (.worldReadable, false): "Anyone can read this conversation without joining."
        case (.shared, false): "Members can read messages sent before they joined. Joining is required."
        }
    }
}

/// The Settings tab of a room's details (DESIGN.md 3.18, Slack's channel details Settings tab `channel-header/043`):
/// one card per setting (Name, Topic, Who can join, Allow Guests, New members can read, Encryption, Internal ID) on the
/// sheet's grey body, drawn as the About tab's cards are, each a 15 pt Bold label over its value with Edit at the
/// trailing end of the label's line; Allow Guests is Slack's checkbox form and Turn On Encryption an action row. An
/// Edit opens a stacked sheet with Cancel and Save Changes. An account not offered room settings sees every value with
/// no Edit, and each card it cannot change ends "Only admins can change this.".
///
/// ```swift
/// let tab = RoomSettingsTabController(model: model, roomName: "Design Review")
/// ```
package final class RoomSettingsTabController: NSViewController {
    /// The model.
    package let model: RoomSettingsModel
    /// The column of cards, Slack's 16 pt apart.
    private let column = FormKit.column([], spacing: DetailsMetrics.cardGap)
    /// Follows the model.
    private var follower: FormFollower?
    /// The state last drawn.
    private var drawn: RoomSettingsState?
    /// The settings last drawn.
    private var drawnSettings: RoomSettings?
    /// The stacked sheet shown, if any.
    package private(set) var editSheet: FormSheetController?
    /// Cards the window adds under the tab's own (Permissions, Roles, Addresses), drawn again with the tab.
    private var administration: [RoomSettingsSection] = []
    /// The mounted section roots in reading order.
    var appendix: [NSView] { administration.map(\.view) }

    /// A card the window puts under the name card (Posting permissions), as Slack places it.
    private var leading: RoomSettingsSection?
    /// The card the leading card follows.
    private weak var leadingAnchor: NSView?

    /// Shows `section` under the name card, or none.
    package func showLeading(_ section: RoomSettingsSection?) {
        leading?.view.removeFromSuperview()
        leading = section
        mountLeading()
    }

    /// Puts the leading card after its anchor.
    private func mountLeading() {
        guard let card = leading?.view, let anchor = leadingAnchor, let index = column.arrangedSubviews.firstIndex(where: { $0 === anchor }) else {
            return
        }
        guard !column.arrangedSubviews.contains(where: { $0 === card }) else { return }
        // In subview order after its anchor too, so VoiceOver reads it where it shows.
        column.addSubview(card, positioned: .above, relativeTo: anchor)
        column.insertArrangedSubview(card, at: index + 1)
        card.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
    }

    /// Mounts fitted sections and preserves the responders of sections that are still present.
    package func showAdministration(_ sections: [RoomSettingsSection]) {
        let old = appendix
        administration = sections
        replaceAppendix(old)
    }
    /// What the appendix's buttons act through, kept while the tab shows them.
    package var adminActions: AnyObject?
    /// The room's rules for the account (its power against the level each state event needs), which decide card by card
    /// whether a setting offers its control; nil while the window has not read them, when only the account decides. The
    /// window sets them again whenever they change while the tab is open.
    package var roomRules: RoomCapabilities? {
        didSet {
            guard roomRules != oldValue else {
                return
            }
            redrawForRoomRules()
        }
    }
    /// Draws the shown settings again under the room's new rules.
    private func redrawForRoomRules() {
        if let drawn {
            drawnSettings = nil
            draw(drawn)
        }
    }
    /// Runs each time the tab is shown (its view unhidden, as the details sheet does when the Settings tab is chosen):
    /// what only a shown tab reads, such as a request to the server, waits for it.
    package var onShown: (@MainActor () -> Void)?
    /// Whether the tab is on show in its sheet: loaded and neither it nor a container hidden.
    package var isShown: Bool {
        isViewLoaded && !view.isHiddenOrHasHiddenAncestor
    }
    /// Follows the view's `isHidden`, which the details sheet sets as tabs are chosen.
    private var shownObservation: NSKeyValueObservation?
    /// The open panel Name and Photo's Choose Photo… asks for a picture (images only, `FileChoosing.choosePicture`):
    /// the window's chooser, which a composition's test column answers with a file.
    private let chooser: any FileChoosing

    /// The tab over `model`, choosing photos through `chooser`.
    package init(model: RoomSettingsModel, chooser: any FileChoosing = PanelFileChooser()) {
        self.model = model
        self.chooser = chooser
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// A scrolling column on the sheet's own background, placed by its host's frame.
    override package func loadView() {
        /* The sheet's grey body: the card colour under a `tileFill` wash, so cards read white on light grey and, in
           dark, graphite cards sit darker than the body, as Slack's details modal draws them. */
        let root = FormSurfaceView(fill: .cardBackground, edge: nil, radius: 0)
        root.translatesAutoresizingMaskIntoConstraints = true
        root.frame = CGRect(x: 0, y: 0, width: 560, height: 640)
        let wash = FormSurfaceView(fill: .detailsBody, edge: nil, radius: 0)
        root.addSubview(wash)
        let document = FlippedFormDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        // The About tab's overlay scroller, so the cards keep Slack's full column.
        let scroll = DetailsScrollView(document: document, alwaysOverlay: true)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(column)
        root.addSubview(scroll)
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            wash.topAnchor.constraint(equalTo: root.topAnchor),
            wash.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            wash.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            wash.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: DetailsMetrics.bodyTop),
            column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -DetailsMetrics.bodyFoot),
            column.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: DetailsMetrics.sideInset),
            column.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -DetailsMetrics.sideInset),
        ])
        /* The host places the tab by frame; these give it a size of its own to fit a window to. */
        for minimum in [root.widthAnchor.constraint(greaterThanOrEqualToConstant: 360), root.heightAnchor.constraint(greaterThanOrEqualToConstant: 320)] {
            minimum.priority = .defaultHigh
            minimum.isActive = true
        }
        view = root
    }

    /// Follows the model, and the view's showing.
    override package func viewDidLoad() {
        super.viewDidLoad()
        shownObservation = view.observe(\.isHidden, options: [.new]) { [weak self] _, change in
            guard change.newValue == false else {
                return
            }
            MainActor.assumeIsolated {
                self?.onShown?()
            }
        }
        follower = FormFollower(host: view) { [weak self] in
            guard let self else {
                return
            }
            self.draw(self.model.state)
        }
        follower?.update()
    }

    /// Applies the model's state in the constraint pass.
    override package func updateViewConstraints() {
        follower?.update()
        super.updateViewConstraints()
    }

    /// Whether `rules` refuse the account the room state event `type`: a known denial, never an unknown answer.
    private static func refuses(_ rules: RoomCapabilities?, _ type: String) -> Bool {
        guard let rules, let eventType = try? EventType(type), case .denied = rules.sendState(eventType, stateKey: "") else {
            return false
        }
        return true
    }

    /// Updates only the appendix, keeping the existing cards and their responders when another section finishes.
    private func replaceAppendix(_ old: [NSView]) {
        for card in old where !appendix.contains(where: { $0 === card }) {
            card.removeFromSuperview()
        }
        let first = column.arrangedSubviews.count - column.arrangedSubviews.filter { shown in
            appendix.contains { $0 === shown }
        }.count
        for (offset, card) in appendix.enumerated() {
            let index = first + offset
            if column.arrangedSubviews.indices.contains(index), column.arrangedSubviews[index] === card {
                continue
            }
            let mounted = column.subviews.contains { $0 === card }
            if mounted {
                column.removeArrangedSubview(card)
            }
            column.insertArrangedSubview(card, at: index)
            if !mounted {
                card.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            }
        }
    }

    /// Whether the account may change the settings.
    private var editable: Bool {
        model.changeAvailability == .offered
    }

    /// Draws `state` with the settings the room shows now (`settingsShown`, which a reading changes in every state): the
    /// groups, and the alert of a question when the state became one. Behind a question and under a save's result the
    /// cards show the room as it is, another member's change included, never the draft as Save was pressed.
    private func draw(_ state: RoomSettingsState) {
        let settings = model.settingsShown
        guard state != drawn || settings != drawnSettings else {
            return
        }
        let entered = state != drawn
        drawn = state
        drawnSettings = settings
        switch state {
        case .editing, .confirmingEncryption, .confirmingGuestsOff:
            show(settings, failure: nil)
        case .saving:
            break
        case .saved(let results):
            let failed = results.first { result in
                switch result.outcome {
                case .applied?: false
                case .failed?, .refused?, nil: true
                }
            }
            let heldByEditor = (editSheet as? SettingsEditSheet)?.ownsSave == true
            show(settings, failure: heldByEditor ? nil : failed.map(RoomCopy.result))
        }
        guard entered else {
            return
        }
        switch state {
        case .confirmingEncryption(let draft): askEncryption(draft)
        case .confirmingGuestsOff: askGuestsOff()
        case .editing, .saving, .saved: break
        }
    }

    /// Lays out the cards for `settings`, one per setting as Slack's Settings tab gives each its card, with `failure`
    /// under the first card when a save was refused.
    private func show(_ settings: RoomSettings, failure: String?) {
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let readOnly = !editable
        let rules = roomRules
        // A setting is locked where the account may not change settings at all, or where the room's rules refuse the
        // account its state event (`m.room.name` and the others); an unknown answer leaves the control to the server.
        let locked: (String) -> Bool = { type in readOnly || Self.refuses(rules, type) }
        let edit: (Bool, Selector) -> (String, Selector)? = { isLocked, action in isLocked ? nil : (FormsCopy.edit, action) }
        let nameLocked = locked("m.room.name")
        let topicLocked = locked("m.room.topic")
        let joinLocked = locked("m.room.join_rules")
        let guestsLocked = locked("m.room.guest_access")
        let historyLocked = locked("m.room.history_visibility")
        let encryptionLocked = locked("m.room.encryption")
        let glyph = DetailsValueGlyph(joinRule: settings.joinRule)
        var encryption: [SettingsRow]
        if settings.encrypted {
            encryption = [
                .label(
                    label: FormsCopy.encryption, value: FormsCopy.encryptedLine, placeholder: false, line: FormsCopy.encryptionFixed, glyph: nil, link: nil,
                    monospaced: false)
            ]
        } else if settings.encryptionChangeFailed {
            // The change turning encryption on failed at the server and holds the room (DC 9.4): nothing is sent in clear
            // until the person tries again or keeps the room unencrypted.
            encryption = [
                .label(
                    label: FormsCopy.encryption, value: L10n.encryptionChangeFailed(), placeholder: false, line: L10n.encryptionChangeFailedLine(), glyph: nil,
                    link: nil, monospaced: false)
            ]
            if !encryptionLocked {
                encryption.append(.action(symbol: .checkmarkShield, title: L10n.encryptionChangeTryAgain(), action: #selector(retryEncryptionChange)))
                encryption.append(.action(symbol: nil, title: L10n.encryptionChangeKeepUnencrypted(), action: #selector(keepUnencrypted)))
            }
        } else {
            encryption = [.label(label: FormsCopy.encryption, value: FormsCopy.notEncrypted, placeholder: false, line: nil, glyph: nil, link: nil, monospaced: false)]
            if !encryptionLocked {
                encryption.append(.action(symbol: .checkmarkShield, title: FormsCopy.turnOnEncryption, action: #selector(turnOnEncryption)))
            }
        }
        let cards: [(String, [SettingsRow], Bool)] = [
            (
                L10n.detailsName(),
                [
                    .label(
                        label: L10n.detailsName(), value: settings.name, placeholder: false, line: settings.encrypted ? L10n.roomSettingsStateNotEncrypted() : nil,
                        glyph: glyph, link: edit(nameLocked, #selector(editName)), monospaced: false)
                ],
                nameLocked
            ),
            (
                FormsCopy.topicLabel,
                [
                    .label(
                        label: FormsCopy.topicLabel, value: settings.topic.isEmpty ? FormsCopy.addATopic : settings.topic, placeholder: settings.topic.isEmpty,
                        line: nil, glyph: nil, link: edit(topicLocked, #selector(editTopic)), monospaced: false)
                ], topicLocked
            ),
            (
                FormsCopy.whoCanJoin,
                [
                    .label(
                        label: FormsCopy.whoCanJoin, value: SettingsWords.joinRule(settings.joinRule), placeholder: false,
                        line: SettingsWords.joinRuleLine(settings.joinRule), glyph: nil, link: edit(joinLocked, #selector(editJoinRule)), monospaced: false)
                ], joinLocked
            ),
            (
                FormsCopy.allowGuests,
                [.toggle(title: FormsCopy.allowGuests, line: FormsCopy.allowGuestsLine, isOn: settings.guests == .allowed, action: guestsLocked ? nil : #selector(guestsToggled(_:)))],
                guestsLocked
            ),
            (
                FormsCopy.newMembersCanRead,
                [
                    .label(
                        label: FormsCopy.newMembersCanRead, value: SettingsWords.history(settings.history), placeholder: false,
                        line: SettingsWords.historyFooter(settings.history, encrypted: settings.encrypted), glyph: nil, link: edit(historyLocked, #selector(editHistory)),
                        monospaced: false)
                ], historyLocked
            ),
            (FormsCopy.encryption, encryption, encryptionLocked && !settings.encrypted),
            (
                FormsCopy.internalID,
                [.label(label: FormsCopy.internalID, value: model.room.rawValue, placeholder: false, line: nil, glyph: nil, link: (FormsCopy.copy, #selector(copyID)), monospaced: true)],
                false
            ),
        ]
        for (index, (title, rows, cardReadOnly)) in cards.enumerated() {
            let card = SettingsCardView.make(rows: rows, target: self, readOnly: cardReadOnly)
            card.setAccessibilityElement(true)
            card.setAccessibilityRole(.group)
            card.setAccessibilityLabel(title)
            column.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            if index == 0 {
                leadingAnchor = card
            }
            if index == 0, let failure {
                let line = FormWeatherLine(failure)
                column.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
                leadingAnchor = line
            }
        }
        mountLeading()
        replaceAppendix([])
    }

    /// Opens `sheet` stacked over the tab, the last save's result dismissed. The sheet is presented only over a window
    /// that is on screen: a tab in a window nobody sees (an offscreen render or composition, or no window at all) keeps
    /// the sheet unpresented, since AppKit runs a sheet begun on a hidden window as a modal session of its own, and the
    /// end of that session stops the main run loop. Closing it dismisses only what was presented.
    private func open(_ sheet: FormSheetController) {
        model.dismiss()
        editSheet = sheet
        sheet.onCancel = { [weak self, weak sheet] in
            if let self, let sheet, self.presentedViewControllers?.contains(sheet) == true {
                self.dismiss(sheet)
            }
            if let editor = sheet as? SettingsEditSheet, editor.ownsSave, editor.saveProblem != nil {
                self?.model.dismiss()
            }
            self?.editSheet = nil
        }
        if let window = FormKit.window(of: view), window.isVisible {
            presentSheet(sheet)
        }
    }

    /// Edit on the Name row.
    @objc package func editName() {
        guard editable, !Self.refuses(roomRules, "m.room.name") || !Self.refuses(roomRules, "m.room.avatar") else { return }
        let sheet = SettingsEditSheet(model: model, kind: .name)
        sheet.chooser = chooser
        open(sheet)
    }

    /// Edit on the Topic row.
    @objc package func editTopic() {
        guard editable, !Self.refuses(roomRules, "m.room.topic") else { return }
        open(SettingsEditSheet(model: model, kind: .topic))
    }

    /// Edit on Who can join.
    @objc package func editJoinRule() {
        open(SettingsEditSheet(model: model, kind: .joinRule))
    }

    /// Edit on New members can read.
    @objc package func editHistory() {
        open(SettingsEditSheet(model: model, kind: .history))
    }

    /// The Allow Guests switch changed: the change is saved at once (a guest is asked first). While another save runs the
    /// box goes back to what the room keeps, never showing a value that was not saved (second audit S7).
    @objc private func guestsToggled(_ sender: DetailsCheckbox) {
        model.dismiss()
        var draft = model.settingsShown
        draft = draft.with(guests: sender.isOn ? .allowed : .notAllowed)
        if !model.save(draft) {
            sender.isOn = model.settingsShown.guests == .allowed
        }
    }

    /// Turn On Encryption….
    @objc private func turnOnEncryption() {
        model.dismiss()
        model.save(model.settingsShown.with(encrypted: true))
    }

    /// Try Again on a failed change of the room's encryption.
    @objc private func retryEncryptionChange() {
        model.dismiss()
        model.retryEncryptionChange()
    }

    /// Keep Unencrypted after a failed change of the room's encryption.
    @objc private func keepUnencrypted() {
        model.dismiss()
        model.keepUnencrypted()
    }

    /// Copy on Internal ID.
    @objc private func copyID() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.room.rawValue, forType: .string)
    }

    /// The Turn On Encryption question ([C68]), the app's own prompt: Turn On, the default, after Cancel; nothing is
    /// destructive. Encryption changes the room for everyone and cannot be undone, so Turn On refuses the first click
    /// from another app (`FirstClick.swift`), which a system alert's button would take.
    package static func encryptionPrompt(name: String) -> PromptSheet {
        PromptSheet(
            question: PromptQuestion(
                title: "Turn On Encryption for \u{201C}\(name)\u{201D}?",
                detail: "Once it's on, encryption can't be turned off. Link previews stop for new messages.", confirm: "Turn On",
                cancel: FormsCopy.cancel))
    }

    /// The Stop Allowing Guests question, the app's own prompt: Stop Allowing Guests destructive with no Return, Cancel
    /// the default. Every member sees guests kept out, so Stop Allowing Guests refuses the first click from another app.
    package static func guestsOffPrompt() -> PromptSheet {
        let sheet = PromptSheet(
            question: PromptQuestion(
                title: GuestCopy.stopAllowingGuestsTitle, detail: GuestCopy.stopAllowingGuestsBody, confirm: GuestCopy.stopAllowingGuestsButton,
                cancel: FormsCopy.cancel, destructive: true))
        _ = sheet.view
        sheet.cancelButton?.keyEquivalent = "\r"
        return sheet
    }

    /// Asks before switching encryption on.
    private func askEncryption(_ settings: RoomSettings) {
        present(Self.encryptionPrompt(name: settings.name)) { [weak self] confirmed in
            confirmed ? self?.model.confirmEncryption() : self?.model.declineEncryption()
        }
    }

    /// Asks a guest before it keeps guests out.
    private func askGuestsOff() {
        present(Self.guestsOffPrompt()) { [weak self] confirmed in
            confirmed ? self?.model.confirmGuestsOff() : self?.model.declineGuestsOff()
        }
    }

    /// Shows `prompt` stacked over the tab, answering whether its confirming button was chosen; Cancel, the close × and
    /// Escape answer no. As with the edit sheets (`open`), the prompt is presented only over a window that is on screen,
    /// so a tab in a window nobody sees (an offscreen composition) leaves the question to the model's own confirm and
    /// decline.
    private func present(_ prompt: PromptSheet, answer: @escaping @MainActor (Bool) -> Void) {
        guard let window = FormKit.window(of: view), window.isVisible else {
            return
        }
        prompt.onEnd = { [weak self, weak prompt] response in
            if let self, let prompt, self.presentedViewControllers?.contains(prompt) == true {
                self.dismiss(prompt)
            }
            answer(response == .alertFirstButtonReturn)
        }
        presentSheet(prompt)
    }
}

/// A stacked sheet of the Settings tab (3.18.1): the title, the controls, Cancel and Save Changes, which is enabled once
/// its section changed and saves that section in one change. The room's settings may change under an open sheet
/// (another member's change shows in the tab while it is open), so the sheet saves only its own section, set on the
/// settings the tab shows when Save Changes is pressed, and keeps the rows it listed when it opened.
package final class SettingsEditSheet: FormSheetController {
    /// What the sheet edits.
    package enum Kind: Sendable {
        /// Name and Photo (3.18.2).
        case name
        /// Edit Topic (3.18.3).
        case topic
        /// Who Can Join (3.18.4).
        case joinRule
        /// Who Can Read History (3.18.5).
        case history
    }

    /// The model.
    package let model: RoomSettingsModel
    /// What the sheet edits.
    package let kind: Kind
    /// The settings as the sheet opened, with its section as edited; only that section is saved (`edited`).
    package private(set) var draft: RoomSettings
    /// The settings as the sheet opened: a section whose draft still equals them was not edited, so Save sends the value
    /// the tab shows when it is pressed, never this one back.
    private let opened: RoomSettings
    /// The rules Who Can Join lists, the same list whichever row is chosen and whatever rule another member sets while
    /// the sheet is open: those for the rule the room had when the sheet opened, so its space rows and an unrecognised
    /// rule stay, the person can click back to the rule they started from, and a row's place always names its rule.
    package let joinRules: [RoomJoinRule]
    /// The text field of a name or topic sheet.
    private var box: FormTextBox?
    /// Save Changes.
    private var save: FormButton?
    /// The photo chosen in Name and Photo, saved with the name (3.18.2).
    package private(set) var photo = RoomPhotoEdit.unchanged
    /// The photo's Edit button in Name and Photo.
    package private(set) var editPhotoButton: FormButton?
    /// Shows the photo's Edit menu under its button; tests replace it to hold the menu instead.
    package var showMenu: (NSMenu, NSView) -> Void = { menu, anchor in
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }
    /// Chooses the photo's file: the open panel for one picture (images only, `FileChoosing.choosePicture`), run as a
    /// sheet on the sheet's own window (`FilePanels`); tests answer with a file.
    package var chooser: any FileChoosing = PanelFileChooser()
    /// Decodes a chosen file's picture once, when it is chosen, away from the main actor, so a large file never stalls
    /// the sheet; nil when the file is not a picture Image I/O can read. Tests answer with a picture or with none.
    package var readPhoto: @Sendable (URL) async -> CGImage? = { url in await SettingsEditSheet.picture(at: url) }
    /// The read of the chosen file while it runs.
    private let photoReads = ModelTasks(census: .standalone())
    /// The newest read's number: a read a newer choice replaced is dropped when it ends.
    private var photoAttempt = 0
    /// The chosen file's picture, decoded once when it was chosen, so drawing the sheet again reads nothing.
    private var chosenPicture: CGImage?
    /// Why the last chosen file was not taken, shown under the photo until another file is chosen.
    package private(set) var photoProblem: String?
    /// Why the last Save Changes did not save.
    package private(set) var saveProblem: String?
    /// The page of the account limit the last save was refused for, which Learn More opens; nil when it was not a limit
    /// or the server gave no http(s) page.
    private var saveLimitPage: URL?
    /// Whether the last save was refused for an account limit: its line then offers no Try Again (DESIGN 3.21.3).
    private var saveRefusedForLimit = false
    /// Opens a page in the default browser: an account limit's Learn More (tests read what it opens).
    package var openPage: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Whether the save result belongs to this sheet rather than the room settings tab.
    package private(set) var ownsSave = false
    /// Whether the editor is waiting on its submission.
    private var saving = false
    /// A saved photo remains visible if the accompanying name was refused.
    private var appliedPhoto: RoomPhotoEdit?
    /// Watches the result even when the same editor remains mounted.
    private var submission: FormFollower?

    /// A sheet editing `kind` of `model`'s settings.
    package init(model: RoomSettingsModel, kind: Kind) {
        self.model = model
        self.kind = kind
        draft = model.settingsShown
        opened = model.settingsShown
        joinRules = model.pickableJoinRules(current: model.settingsShown.joinRule)
        super.init()
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows the sheet.
    override package func viewDidLoad() {
        super.viewDidLoad()
        build()
        submission = FormFollower(host: view) { [weak self] in
            guard let self else { return }
            followSave(model.state)
        }
        submission?.update()
    }

    /// Applies the result during the sheet's next constraint pass.
    override package func updateViewConstraints() {
        submission?.update()
        super.updateViewConstraints()
    }

    /// Builds the sheet for the draft.
    private func build() {
        let cancel = FormKit.dialogButton(FormsCopy.cancel, style: .outlined)
        cancel.target = self
        cancel.action = #selector(cancelPressed)
        cancel.isEnabled = !saving
        let save = FormKit.dialogButton(FormsCopy.saveChanges, style: .green)
        save.refusesFirstClick = true
        save.target = self
        save.action = #selector(savePressed)
        save.keyEquivalent = "\r"
        self.save = save
        var body: [NSView] = []
        var first: NSView?
        let width: CGFloat
        let title: String
        switch kind {
        case .name:
            title = FormsCopy.nameAndPhoto
            width = SheetShellSize.compact.width
            let photo = photoEditor(saving: saving)
            let field = FormTextBox(text: draft.name, placeholder: FormsCopy.namePlaceholder)
            field.onChange = { [weak self] text in self?.changed(self?.draft.with(name: text)) }
            field.field.isEditable = !saving
            box = field
            first = field.field
            let column = FormKit.labelled(FormsCopy.nameLabel, field)
            body = [photo] + [photoProblem.map { FormWeatherLine($0) }].compactMap(\.self) + [column]
        case .topic:
            // Keep a paragraph visible for review without moving the dialog as each line wraps.
            title = FormsCopy.editTopic
            width = SheetShellSize.standard.width
            save.title = FormsCopy.save
            let field = FormTextBox(dialogText: draft.topic, placeholder: FormsCopy.addATopic, lines: 4)
            field.onChange = { [weak self] text in self?.changed(self?.draft.with(topic: text)) }
            field.field.isEditable = !saving
            box = field
            first = field.field
            let font = FormKit.helpFont
            let bold = FabricFont.font(size: font.pointSize, weight: .bold, design: .standard)
            let words = FormsCopy.topicHelp(name: draft.name)
            let help = FormKit.label(parts: [(words.before, font, .metaText), (words.name, bold, .metaText), (words.after, font, .metaText)], lines: 0)
            let column = NSStackView(views: [field, help])
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = 6
            column.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([field.widthAnchor.constraint(equalTo: column.widthAnchor), help.widthAnchor.constraint(equalTo: column.widthAnchor)])
            body = [column]
        case .joinRule:
            title = "Who can join"
            width = SheetShellSize.standard.width
            let rules = joinRules
            let rows = rules.enumerated().map { index, rule in
                let row = FormChoiceRow(
                    title: SettingsWords.joinRule(rule), line: SettingsWords.joinRuleLine(rule), selected: rule == draft.joinRule, target: self,
                    action: #selector(rulePressed(_:)))
                row.radio.isEnabled = !saving
                row.radio.tag = index
                return row
            }
            body = [FormChoiceList(question: title, rows: rows, spacing: 10)]
        case .history:
            title = "Who can read history"
            width = SheetShellSize.compact.width
            let choices: [RoomHistory] = [.invited, .joined, .shared, .worldReadable]
            let rows = choices.enumerated().map { index, history in
                let row = FormChoiceRow(title: SettingsWords.history(history), line: nil, selected: history == draft.history, target: self, action: #selector(historyPressed(_:)))
                row.radio.isEnabled = !saving
                row.radio.tag = index
                return row
            }
            body = [FormChoiceList(question: title, rows: rows, spacing: 8)]
            if let footer = SettingsWords.historyFooter(draft.history, encrypted: model.settingsShown.encrypted) {
                body.append(FormKit.label(footer, font: FormKit.helpFont, ink: .metaText, lines: 2))
            }
        }
        let notice: NSView?
        if saving {
            let indicator = SlackSpinnerView()
            let sentence = FormKit.label(FormsCopy.savingSettings, font: FormKit.metaFont, ink: .metaText, lines: 2)
            notice = AppKitFormLayout.submissionProgress(indicator: indicator, sentence: sentence)
        } else if let saveProblem, saveRefusedForLimit {
            // An account limit would be met again: its line, Learn More when the server gave its page, no Try Again (C-303).
            notice = saveLimitPage == nil
                ? FormWeatherLine(saveProblem)
                : FormWeatherLine(saveProblem, buttonTitle: FormsCopy.learnMore, target: self, action: #selector(learnMorePressed))
        } else if let saveProblem {
            notice = FormWeatherLine(
                saveProblem, buttonTitle: FormsCopy.tryAgain, target: self, action: #selector(savePressed), reach: .others)
        } else {
            notice = nil
        }
        save.isEnabled = !saving && hasChanges
        // The field editor handles Return before the window's default button gets it.
        box?.onReturn = { [weak save] in
            guard let save, save.isEnabled else { return }
            save.performClick(nil)
        }
        let sheet = FormSheetView(width: width, title: title, body: body, buttons: [cancel, save], notice: notice, dialog: true)
        sheet.edge = .detailsEdge
        sheet.radius = AppKitConfirmationLayout.radius
        sheet.close.isEnabled = !saving
        show(sheet, firstResponder: saving ? nil : first)
    }

    /// The saved portrait, a prospective file, or the fallback preview of a removal.
    private func photoEditor(saving: Bool) -> NSView {
        let avatar = AvatarView(side: AppKitRoomPhotoEditorLayout.portraitSide, surface: .card)
        let fallback = AvatarContent.roomMonogram(roomID: model.room.rawValue, name: draft.name)
        switch photo {
        case .unchanged:
            let address = model.settingsShown.avatar
            avatar.show(fallback, photo: address, from: address == nil ? nil : model.avatarSource)
        case .choose:
            avatar.show(chosenPicture.map(AvatarContent.photo) ?? fallback)
        case .remove:
            avatar.show(fallback)
        }
        guard model.photoOffered else {
            editPhotoButton = nil
            return AppKitRoomPhotoEditorLayout.make(portrait: avatar, edit: nil)
        }
        let edit = RoomPhotoEditButton.make()
        edit.isEnabled = !saving
        edit.target = self
        edit.action = #selector(editPhotoPressed(_:))
        edit.choosePhoto = { [weak self] in self?.choosePhotoChosen() }
        if offersPhotoRemoval {
            edit.removePhoto = { [weak self] in self?.removePhotoChosen() }
        }
        editPhotoButton = edit
        return AppKitRoomPhotoEditorLayout.make(portrait: avatar, edit: edit)
    }

    /// Shows Remove Photo only while there is a current or newly selected image that can be removed.
    private var offersPhotoRemoval: Bool {
        switch photo {
        case .unchanged: model.settingsShown.avatar != nil
        case .choose: true
        case .remove: false
        }
    }

    /// Whether the sheet holds something to save: its section changed or a chosen photo.
    private var hasChanges: Bool {
        edited != model.settingsShown || photoToSubmit != .unchanged
    }

    /// An already applied photo is not uploaded again if the name needs retrying.
    private var photoToSubmit: RoomPhotoEdit {
        photo == appliedPhoto ? .unchanged : photo
    }

    /// What Save Changes saves: the settings the tab shows now with this sheet's section as edited, so a name, topic,
    /// rule or history another member changed while the sheet was open is kept, never sent back as the sheet first read
    /// it (3.18.1: saving sends only that section's change). A section the person left as it opened is not edited and
    /// stays as the tab shows it: choosing only a photo in Name and Photo saves the photo alone, even when another member
    /// renamed the room meanwhile.
    package var edited: RoomSettings {
        let shown = model.settingsShown
        return switch kind {
        case .name: draft.name == opened.name ? shown : shown.with(name: draft.name)
        case .topic: draft.topic == opened.topic ? shown : shown.with(topic: draft.topic)
        case .joinRule: draft.joinRule == opened.joinRule ? shown : shown.with(joinRule: draft.joinRule)
        case .history: draft.history == opened.history ? shown : shown.with(history: draft.history)
        }
    }

    /// The picture of the file at `url`, read and decoded on the concurrent pool, nil when it is not a picture AppKit
    /// can read.
    @concurrent
    package nonisolated static func picture(at url: URL) async -> CGImage? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return NSBitmapImageRep(data: data)?.cgImage
    }

    /// Waits for the chosen file's read, when one runs.
    package func photoSettled() async {
        await photoReads.settled()
    }

    /// The photo's Edit menu offers Choose Photo and the currently available removal.
    package func photoMenu() -> NSMenu {
        let menu = NSMenu()
        let choose = NSMenuItem(title: FormsCopy.choosePhoto, action: #selector(choosePhotoChosen), keyEquivalent: "")
        choose.target = self
        menu.addItem(choose)
        if offersPhotoRemoval {
            let remove = NSMenuItem(title: AccountFormCopy.removePhoto, action: #selector(removePhotoChosen), keyEquivalent: "")
            remove.target = self
            menu.addItem(remove)
        }
        return menu
    }

    /// The photo's Edit was pressed: its menu opens under it.
    @objc private func editPhotoPressed(_ sender: NSButton) {
        showMenu(photoMenu(), sender)
    }

    /// Choose Photo… was chosen: the open panel runs as a sheet on the sheet's own window, which shows where the room's
    /// window was placed; the chosen image shows in the avatar and Save Changes saves it with the name.
    @objc private func choosePhotoChosen() {
        guard !saving else { return }
        chooser.choosePicture(on: FormKit.window(of: view)) { [weak self] file in
            if let file {
                self?.choose(file)
            }
        }
    }

    /// Removes the draft picture, leaving the actual room unchanged until Save Changes.
    @objc private func removePhotoChosen() {
        guard !saving, offersPhotoRemoval else { return }
        keepTypedText()
        photoAttempt += 1
        photoReads.cancelAll()
        chosenPicture = nil
        photoProblem = nil
        let alreadyUploaded = if case .choose = appliedPhoto { true } else { false }
        photo = model.settingsShown.avatar != nil || alreadyUploaded ? .remove : .unchanged
        build()
    }

    /// `file` was chosen: its picture is read once, away from the main actor, and taken when the read ends.
    private func choose(_ file: URL) {
        keepTypedText()
        photoAttempt += 1
        let attempt = photoAttempt
        let read = readPhoto
        photoReads.cancelAll()
        photoReads.spawn { [weak self] in
            let picture = await read(file)
            guard let self, self.photoAttempt == attempt else {
                return
            }
            self.take(picture, from: file)
        }
    }

    /// The chosen file's read ended: its picture shows in the avatar and Save Changes saves it, or the sheet says why it
    /// was not taken.
    private func take(_ picture: CGImage?, from file: URL) {
        keepTypedText()
        guard let picture else {
            photoProblem = FormsCopy.notAPicture(file.lastPathComponent)
            build()
            return
        }
        photoProblem = nil
        chosenPicture = picture
        photo = .choose(RoomPhotoChoice(file: file))
        build()
    }

    /// Keeps the name typed so far in the draft before the sheet is drawn again.
    private func keepTypedText() {
        guard let box else { return }
        switch kind {
        case .name: draft = draft.with(name: box.text)
        case .topic: draft = draft.with(topic: box.text)
        case .history, .joinRule: break
        }
    }

    /// The draft changed.
    private func changed(_ newer: RoomSettings?) {
        guard let newer else {
            return
        }
        draft = newer
        save?.isEnabled = hasChanges
    }

    /// A join rule was chosen.
    @objc private func rulePressed(_ sender: NSButton) {
        let rules = joinRules
        guard rules.indices.contains(sender.tag) else {
            return
        }
        draft = draft.with(joinRule: rules[sender.tag])
        build()
    }

    /// A history choice was chosen; the footer follows it before saving.
    @objc private func historyPressed(_ sender: NSButton) {
        let choices: [RoomHistory] = [.invited, .joined, .shared, .worldReadable]
        guard choices.indices.contains(sender.tag) else {
            return
        }
        draft = draft.with(history: choices[sender.tag])
        build()
    }

    /// Fills the sheet for a render or a test with `draft`.
    package func prefill(_ draft: RoomSettings) {
        self.draft = draft
        build()
    }

    /// Cancel was pressed.
    @objc private func cancelPressed() {
        cancel()
    }

    /// A busy write has no cancellation route. Cancel and Escape return after the result.
    override package func cancel() {
        guard !saving else { return }
        super.cancel()
    }

    /// Learn More after a save refused for an account limit: the limit's page.
    @objc private func learnMorePressed() {
        saveLimitPage.map(openPage)
    }

    /// Saves the editor's draft and reserves the result for this sheet.
    @objc private func savePressed() {
        guard !saving else { return }
        keepTypedText()
        model.dismiss()
        guard model.save(edited, photo: photoToSubmit) else {
            saveProblem = FormsCopy.anotherSaveRuns
            build()
            return
        }
        ownsSave = true
        saving = true
        saveProblem = nil
        saveRefusedForLimit = false
        saveLimitPage = nil
        if case .saved = model.state {
            followSave(model.state)
        } else {
            build()
        }
    }

    /// Only a successful save closes the editor. Failure keeps the draft and the retry above its actions.
    private func followSave(_ state: RoomSettingsState) {
        guard saving, case .saved(let results) = state else { return }
        saving = false
        if results.contains(where: { result in
            switch result.change {
            case .photo, .removePhoto: result.outcome == .applied
            default: false
            }
        }) {
            appliedPhoto = photo
        }
        if let refused = results.first(where: { $0.outcome != .applied }) {
            saveProblem = RoomCopy.result(refused, server: model.server)
            if case .failed(let failure)? = refused.outcome, RoomAdminCopy.accountLimit(failure, server: model.server) != nil {
                saveRefusedForLimit = true
                saveLimitPage = RoomAdminCopy.limitPage(failure)
            } else {
                saveRefusedForLimit = false
                saveLimitPage = nil
            }
            build()
        } else {
            cancel()
        }
    }
}

extension RoomSettings {
    /// These settings with `name`.
    package func with(name: String) -> RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: guests, encryptionChangeFailed: encryptionChangeFailed, avatar: avatar)
    }

    /// These settings with `topic`.
    package func with(topic: String) -> RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: guests, encryptionChangeFailed: encryptionChangeFailed, avatar: avatar)
    }

    /// These settings with `joinRule`.
    package func with(joinRule: RoomJoinRule) -> RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: guests, encryptionChangeFailed: encryptionChangeFailed, avatar: avatar)
    }

    /// These settings with `history`.
    package func with(history: RoomHistory) -> RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: guests, encryptionChangeFailed: encryptionChangeFailed, avatar: avatar)
    }

    /// These settings with `encrypted`.
    package func with(encrypted: Bool) -> RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: guests, encryptionChangeFailed: encryptionChangeFailed, avatar: avatar)
    }

    /// These settings with `encryptionChangeFailed`.
    package func with(encryptionChangeFailed: Bool) -> RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: guests, encryptionChangeFailed: encryptionChangeFailed, avatar: avatar)
    }

    /// These settings with `guests`.
    package func with(guests: RoomGuests) -> RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: guests, encryptionChangeFailed: encryptionChangeFailed, avatar: avatar)
    }
}

/// A line under a person row's name (a ban's reason) in `metaText`, wrapping over at most a few lines and ending in an
/// ellipsis past them; once cut it offers its whole text on hover, and a line shown whole offers none (C-394).
private final class PersonDetailLine: NSTextField {
    /// A line of `text` in `font`, over at most `lines` lines.
    convenience init(_ text: String, font: NSFont, lines: Int) {
        self.init(wrappingLabelWithString: text)
        self.font = font
        textColor = FabricColor.color(.metaText)
        maximumNumberOfLines = lines
        lineBreakMode = .byWordWrapping
        cell?.truncatesLastVisibleLine = true
        isSelectable = false
        drawsBackground = false
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    /// The new size, and the whole text on hover when the line no longer fits in it.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let whole = NSAttributedString(string: stringValue, attributes: [.font: font as Any]).boundingRect(
            with: NSSize(width: newSize.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let cut = newSize.width > 0 && whole.height.rounded(.up) > newSize.height + 1
        toolTip = cut ? stringValue : nil
    }
}
