package import AppKit
internal import FabricComponents
package import FabricCore
internal import FabricComponents
internal import FabricPresentation
internal import FabricStrings
internal import FabricAccount
package import FabricSync
package import Foundation

/// One row of a Settings tab card (DESIGN.md 3.13.2's row forms, as 3.18.1 uses them), drawn as the About tab draws
/// its rows and as Slack's channel details Settings tab draws its own (`channel-header/043`).
@MainActor
package enum SettingsRow {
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
package struct SettingsPersonRow {
    /// The person's user ID, which picks their default avatar.
    package let user: String
    /// The name shown.
    package let name: UserText
    /// The lines under the name, each in `metaText`.
    package let lines: [String]
    /// What VoiceOver reads for the row.
    package let spoken: String
    /// The trailing button's title and action, when the person may be acted on.
    package let button: (title: String, action: Selector)?
    /// The pending action sentence, when the row is waiting for its write.
    let progress: String?
    /// The role pill, in a compact Settings Roles row.
    let role: String?
    /// The account whose local room state names the person.
    let avatars: (any RoomAvatarImages)?
    /// The room that the row describes.
    let room: RoomId?

    /// A row of its parts.
    package init(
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

/// A person row of a Settings card: one element for VoiceOver reading the row, with its button as a named action, and a
/// right-click menu holding that action; both press the row's button, so each way runs the one handler the button has.
package final class SettingsPersonRowView: NSView {
    /// The trailing button, when the row has one.
    package let button: FormButton?
    /// The person's user ID.
    package let user: String

    /// A row showing `row`, its button sending to `target`.
    init(row: SettingsPersonRow, target: AnyObject?) {
        button = row.button.map { FormKit.button($0.title, style: .outlined) }
        user = row.user
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let variant: AppKitSettingsPersonLayout.Variant = row.role == nil ? .moderation : .role
        let avatar = AvatarView(side: variant.portraitSide, surface: .card)
        avatar.translatesAutoresizingMaskIntoConstraints = false
        if let user = try? UserId(row.user) {
            avatar.show(person: user, in: row.room, from: row.avatars)
        }
        let name = FormKit.label(
            row.name.revealForDisplay(), font: FabricFont.font(size: variant.titleSize, weight: .semibold, design: .standard), ink: .bodyText)
        let lines = row.lines.map {
            FormKit.label($0, font: FabricFont.font(size: variant.detailSize, weight: .regular, design: .standard), ink: .metaText, lines: 2)
        }
        let text = FormKit.column([name] + lines, spacing: variant.detailGap)
        if let button, let action = row.button?.action {
            button.target = target
            button.action = action
            // The button acts on the room for others to see, and refuses a click that only brings Fabric forward.
            button.refusesFirstClick = true
        }
        let badge = row.role.map { role in
            let font = FabricFont.font(size: AppKitSettingsPersonLayout.roleFontSize, weight: .semibold, design: .standard)
            return AppKitSettingsPersonLayout.roleBadge(role, font: font) { native in
                let appearance = DesignAppearance(native)
                return CountBadgeColours(
                    fill: FabricColor.resolved(.rowHover, in: appearance).color, ink: FabricColor.resolved(.metaText, in: appearance).color)
            }
        }
        let status = row.progress.map { sentence in
            let words = FormKit.label(sentence, font: FormKit.metaFont, ink: .metaText)
            return AppKitFormLayout.submissionProgress(indicator: SlackSpinnerView(), sentence: words)
        }
        let accessories: [NSView?] = [button, badge, status]
        let accessory = AppKitSettingsPersonLayout.accessoryGroup(accessories.compactMap { $0 })
        AppKitSettingsPersonLayout.install(in: self, variant: variant, portrait: avatar, words: text, accessory: accessory, inset: DetailsMetrics.rowInset)
        accessory?.hideTreeFromVoiceOver()
        avatar.hideFromVoiceOver()
        text.hideTreeFromVoiceOver()
        if row.role != nil {
            toolTip = row.user
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel([row.spoken, row.progress].compactMap { $0 }.joined(separator: ", "))
    }

    /// Rows are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// The row's button as a named action (Unban), through the getter: an outside client (VoiceOver) gets a view's actions
    /// from the getter, not from a list set on it.
    override package func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let button else {
            return nil
        }
        return [
            NSAccessibilityCustomAction(name: button.title) { [weak button] in
                button?.performClick(nil)
                return button != nil
            }
        ]
    }

    /// A right-click on the row: a menu holding the row's button's action, which presses the button; none without one.
    override package func menu(for event: NSEvent) -> NSMenu? {
        guard let button else {
            return nil
        }
        let menu = NSMenu()
        let item = NSMenuItem(title: button.title, action: #selector(NSButton.performClick(_:)), keyEquivalent: "")
        item.target = button
        menu.addItem(item)
        return menu
    }
}

/// A content card of the Settings tab ([C67]), as the About tab's cards: `cardBackground`, radius 9, a 1 pt `hairline`
/// edge, rows with 20 pt side insets and hairlines across the card between them; a read-only card ends with "Only admins
/// can change this.".
package final class SettingsCardView: FormSurfaceView {
    /// The card holding `rows`, sending its controls' actions to `target`, read-only or not.
    package init(rows: [SettingsRow], target: AnyObject?, readOnly: Bool) {
        super.init(fill: .cardBackground, edge: .hairline, radius: DetailsMetrics.cardRadius)
        // A row's hover tint stays inside the card's rounded corners.
        layer?.masksToBounds = true
        let stack = FormKit.column([], spacing: 0)
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let rule = HairlineView()
                rule.translatesAutoresizingMaskIntoConstraints = false
                rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
                stack.addArrangedSubview(rule)
            }
            stack.addArrangedSubview(Self.view(of: row, target: target))
        }
        if readOnly {
            let line = FormKit.label(FormsCopy.onlyAdmins, font: DetailsType.meta, ink: .metaText)
            let holder = NSView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: Self.inset),
                line.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor, constant: -Self.inset),
                line.topAnchor.constraint(equalTo: holder.topAnchor),
                line.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -DetailsMetrics.labelRowPadding),
            ])
            stack.addArrangedSubview(holder)
        }
        FormKit.fillWidth(stack)
        addSubview(stack)
        // The card's edge sits outside its rows, as Slack's (`channel-header/043`): a label row keeps its 76 pt between
        // the edge's 1 pt above and below.
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: DetailsMetrics.cardLine),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -DetailsMetrics.cardLine),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// Cards are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// A row's side insets.
    private static let inset = DetailsMetrics.rowInset

    /// `label` on Slack's line pitch for its font (`DetailsType.pitch(of:)`): 22 pt lines for 15 pt text, 18 pt for 13 pt,
    /// as Slack wraps a setting's sentence.
    private static func lined(_ label: NSTextField) -> NSTextField {
        let ink = label.textColor
        DetailsType.setLined(label, label.stringValue)
        label.textColor = ink
        return label
    }

    /// A label on the 22 pt line of Slack's rows.
    private static func onLine(_ view: NSView) -> NSView {
        let line = NSView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.addSubview(view)
        NSLayoutConstraint.activate([
            line.heightAnchor.constraint(greaterThanOrEqualToConstant: DetailsMetrics.rowLine),
            view.leadingAnchor.constraint(equalTo: line.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: line.trailingAnchor),
            view.centerYAnchor.constraint(equalTo: line.centerYAnchor),
            view.topAnchor.constraint(greaterThanOrEqualTo: line.topAnchor),
        ])
        return line
    }

    /// The view of one row.
    private static func view(of row: SettingsRow, target: AnyObject?) -> NSView {
        let view = SettingsRowView()
        view.translatesAutoresizingMaskIntoConstraints = false
        let padding = DetailsMetrics.labelRowPadding
        switch row {
        case .label(let label, let value, let placeholder, let line, let glyph, let link, let monospaced):
            let title = FormKit.label(label, font: DetailsType.label, ink: .bodyText)
            let valueFont = monospaced ? FabricFont.font(size: 13, weight: .regular, design: .monospaced) : DetailsType.row
            let shown = lined(FormKit.label(value, font: valueFont, ink: placeholder ? .metaText : .bodyText, lines: 3))
            var valueLine: NSView = shown
            if let glyph, !placeholder {
                // Slack's "Channel name" sets the channel's `#` or padlock 5 pt before the name.
                let mark: NSView
                switch glyph {
                case .number: mark = FormKit.label("#", font: DetailsType.row, ink: .bodyText)
                case .lock:
                    let image = NSImageView(image: DetailsGlyphs.filledLock(height: DetailsGlyphMetrics.valueLock))
                    image.contentTintColor = FabricColor.color(.bodyText)
                    mark = image
                }
                valueLine = FormKit.row([mark, shown], spacing: 5)
            }
            var lines: [NSView] = [onLine(title), onLine(valueLine)]
            if let line {
                lines.append(lined(FormKit.label(line, font: DetailsType.meta, ink: .metaText, lines: 2)))
            }
            let text = FormKit.column(lines, spacing: 0)
            view.addSubview(text)
            NSLayoutConstraint.activate([
                view.heightAnchor.constraint(greaterThanOrEqualToConstant: DetailsMetrics.labelRowMinimum),
                text.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
                text.topAnchor.constraint(equalTo: view.topAnchor, constant: padding),
                text.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -padding),
            ])
            if let (title: linkTitle, action) = link.map({ (title: $0.0, action: $0.1) }) {
                let button = LinkButton(title: linkTitle, size: 13, weight: .bold)
                button.target = target
                button.action = action
                button.onLook = { [weak view] state in view?.showLink(state) }
                view.addSubview(button)
                NSLayoutConstraint.activate([
                    button.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -inset),
                    button.centerYAnchor.constraint(equalTo: title.centerYAnchor),
                    text.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -12),
                ])
            } else {
                text.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -inset).isActive = true
            }
            text.hideTreeFromVoiceOver()
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.group)
            view.setAccessibilityLabel([label, value, line].compactMap { $0 }.joined(separator: ", "))
        case .pair(let label, let value, let explanation):
            let size = AppKitSettingsValueLayout.fontSize
            let font = FabricFont.font(size: size, weight: .regular, design: .standard)
            let title = FormKit.label(label, font: font, ink: .bodyText)
            let role = FormKit.label(value, font: font, ink: .metaText)
            title.lineBreakMode = .byTruncatingTail
            AppKitSettingsValueLayout.install(in: view, title: title, trailing: role, inset: inset)
            title.hideFromVoiceOver()
            role.hideFromVoiceOver()
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.group)
            view.setAccessibilityLabel([label, value, explanation].compactMap { $0 }.joined(separator: ", "))
            view.toolTip = explanation
        case .heading(let label, let action):
            let title = FormKit.label(label, font: DetailsType.label, ink: .bodyText)
            title.setVoiceOverHeading()
            let edit = action.map { selector in
                let button = LinkButton(title: FormsCopy.edit, size: AppKitSettingsValueLayout.fontSize, weight: .bold)
                button.target = target
                button.action = selector
                button.onLook = { [weak view] state in view?.showLink(state) }
                return button
            }
            AppKitSettingsValueLayout.install(in: view, title: title, trailing: edit, inset: inset)
        case .toggle(let title, let line, let isOn, let action):
            let titleLabel = FormKit.label(title, font: DetailsType.label, ink: .bodyText)
            let sentence = lined(FormKit.label(line, font: DetailsType.row, ink: .bodyText, lines: 3))
            let box = DetailsCheckbox(isOn: isOn, label: title)
            box.translatesAutoresizingMaskIntoConstraints = false
            box.target = target
            box.action = action
            box.isEnabled = action != nil
            box.setAccessibilityHelp(line)
            let titleLine = onLine(titleLabel)
            let firstLine = onLine(sentence)
            view.addSubview(titleLine)
            view.addSubview(box)
            view.addSubview(firstLine)
            NSLayoutConstraint.activate([
                titleLine.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
                titleLine.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -inset),
                titleLine.topAnchor.constraint(equalTo: view.topAnchor, constant: padding),
                box.leadingAnchor.constraint(equalTo: titleLine.leadingAnchor, constant: DetailsCheckbox.headingTextInset),
                box.widthAnchor.constraint(equalToConstant: DetailsCheckbox.side),
                box.heightAnchor.constraint(equalToConstant: DetailsCheckbox.side),
                box.centerYAnchor.constraint(equalTo: sentence.firstBaselineAnchor, constant: -DetailsType.capCentreAboveBaseline(for: DetailsType.row)),
                firstLine.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: DetailsCheckbox.sentenceIndent),
                firstLine.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -inset),
                firstLine.topAnchor.constraint(equalTo: titleLine.bottomAnchor),
                firstLine.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
            ])
            view.hideFromVoiceOver()
        case .action(let symbol, let title, let action):
            let button = LinkButton(title: title, size: 15, weight: .bold, ink: .bodyText)
            button.target = target
            button.action = action
            button.onLook = { [weak view] state in view?.showLink(state) }
            view.addSubview(button)
            var leading: CGFloat = inset
            if let symbol {
                let glyph = FormKit.symbol(symbol, size: 17, ink: .bodyText)
                glyph.hideFromVoiceOver()
                view.addSubview(glyph)
                NSLayoutConstraint.activate([
                    glyph.centerXAnchor.constraint(equalTo: view.leadingAnchor, constant: inset + 10.5),
                    glyph.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                ])
                leading = inset + 33
            }
            NSLayoutConstraint.activate([
                view.heightAnchor.constraint(equalToConstant: DetailsMetrics.row),
                button.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: leading),
                button.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            ])
        case .person(let person):
            return SettingsPersonRowView(row: person, target: target)
        case .note(let text):
            let label = FormKit.label(text, font: FabricFont.font(size: 14, weight: .regular, design: .standard), ink: .metaText, lines: 2)
            view.addSubview(label)
            NSLayoutConstraint.activate([
                view.heightAnchor.constraint(greaterThanOrEqualToConstant: DetailsMetrics.row),
                label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
                label.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -inset),
                label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            ])
        case .status(let status):
            status.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(status)
            NSLayoutConstraint.activate([
                view.heightAnchor.constraint(greaterThanOrEqualToConstant: DetailsMetrics.row),
                status.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
                status.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -inset),
                status.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                status.topAnchor.constraint(greaterThanOrEqualTo: view.topAnchor, constant: padding / 2),
                status.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -padding / 2),
            ])

        }
        return view
    }
}

/// A row of a Settings tab card: tinted `rowHover` while its link (its "Edit", "Copy" or action words) is hovered where
/// a click reaches it, and one step more while the link is pressed, as Slack's channel settings rows tint
/// (`channel-management/021`, `023`).
final class SettingsRowView: NSView {
    /// The tint drawn now.
    private(set) var linkState: ContentButtonState = .rest

    /// Tints the row for its link's `state`.
    func showLink(_ state: ContentButtonState) {
        linkState = state
        wantsLayer = true
        layer?.backgroundColor = ContentButtonLook.fill(of: .plain, in: state, appearance: DesignAppearance(effectiveAppearance))?.cgColor
    }

    /// Re-resolves the tint.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if linkState != .rest {
            showLink(linkState)
        }
    }
}

/// A text link drawn as Slack's "Edit": 13 pt Bold in `link`, no bezel; an action row's words in another ink. It shows
/// the pointing hand where a click reaches it (`PointerHand`) and tells its row its hover (`PointerHover`, only where a
/// click would reach it) and press, which the row shows as its tint (`onLook`).
package final class LinkButton: NSButton, PointerHoverable {
    /// Whether the link changes the room for other people at once (Unblock), so a click that only brings Fabric forward
    /// does not press it (`FirstClick.swift`); a link that opens a question or a sheet takes that click.
    package var refusesFirstClick = false
    /// The hover: only where the pointer is over the link and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where a click on the link acts.
    package let pointerHand = PointerHand()
    /// Whether the pointer is over the link where a click would reach it.
    package private(set) var isHovered = false {
        didSet { if isHovered != oldValue { onLook(lookState) } }
    }
    /// Whether the mouse is down on the link.
    package private(set) var isPressed = false {
        didSet { if isPressed != oldValue { onLook(lookState) } }
    }
    /// Hears each change of the link's state, which its row shows.
    package var onLook: (ContentButtonState) -> Void = { _ in }

    /// A link reading `title`.
    package init(title: String, size: CGFloat = 13, weight: FontWeight = .bold, ink: ColourRole = .link) {
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        translatesAutoresizingMaskIntoConstraints = false
        attributedTitle = NSAttributedString(
            string: title, attributes: [.font: FabricFont.font(size: size, weight: weight, design: .standard), .foregroundColor: FabricColor.color(ink)])
        setVoiceOverLabel(title)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// Links are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The state the row shows: pressed over hovered over rest.
    package var lookState: ContentButtonState {
        isPressed ? .pressed : isHovered ? .hovered : .rest
    }

    /// Follows the pointer hover; a disabled link takes none.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered && isEnabled
    }

    /// The cell's tracking highlights or unhighlights the link: the pressed tint follows.
    override package func highlight(_ flag: Bool) {
        super.highlight(flag)
        isPressed = flag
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
        switch history {
        case .invited: "Since they were invited"
        case .joined: "Since they joined"
        case .shared: "Everything"
        case .worldReadable: "Anyone, even without joining"
        }
    }

    /// The footer of `history` in an encrypted room or not (3.18.5); nil where it has none.
    package static func historyFooter(_ history: RoomHistory, encrypted: Bool) -> String? {
        switch (history, encrypted) {
        case (.shared, true), (.worldReadable, true): "Encrypted messages sent with this setting may be shared with people invited later."
        case (.joined, _): "New members can't read messages sent before they joined."
        case (.invited, _): "New members can't read messages sent before they were invited."
        case (.worldReadable, false): "Anyone can read this conversation without joining."
        case (.shared, false): nil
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
    package var appendix: [NSView] = [] {
        didSet { replaceAppendix(oldValue) }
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
            if let drawn {
                drawnSettings = nil
                draw(drawn)
            }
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
        let wash = FormSurfaceView(fill: .localNoticeFill, edge: nil, radius: 0)
        root.addSubview(wash)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let document = SettingsDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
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
                FormsCopy.nameLabel,
                [
                    .label(
                        label: FormsCopy.nameLabel, value: settings.name, placeholder: false, line: settings.encrypted ? L10n.roomSettingsStateNotEncrypted() : nil,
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
            let card = SettingsCardView(rows: rows, target: self, readOnly: cardReadOnly)
            card.setAccessibilityElement(true)
            card.setAccessibilityRole(.group)
            card.setAccessibilityLabel(title)
            column.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            if index == 0, let failure {
                let line = FormWeatherLine(failure)
                column.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            }
        }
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
        let sheet = SettingsEditSheet(model: model, kind: .name)
        sheet.chooser = chooser
        open(sheet)
    }

    /// Edit on the Topic row.
    @objc package func editTopic() {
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

/// The scroll view's flipped document.
private final class SettingsDocumentView: NSView {
    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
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
            title = "Edit topic"
            width = SheetShellSize.compact.width
            let field = FormTextBox(text: draft.topic, placeholder: FormsCopy.topicPlaceholder, lines: 3)
            field.onChange = { [weak self] text in self?.changed(self?.draft.with(topic: text)) }
            field.field.isEditable = !saving
            box = field
            first = field.field
            let column = FormKit.labelled(FormsCopy.topicLabel, field)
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
        } else if let saveProblem {
            notice = FormWeatherLine(
                saveProblem, buttonTitle: FormsCopy.tryAgain, target: self, action: #selector(savePressed), reach: .others)
        } else {
            notice = nil
        }
        save.isEnabled = !saving && hasChanges
        let sheet = FormSheetView(width: width, title: title, body: body, buttons: [cancel, save], notice: notice)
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
            saveProblem = RoomCopy.result(refused)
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
