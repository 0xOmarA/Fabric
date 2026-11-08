package import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricAccount
package import Foundation

/// One row of a Settings tab card (DESIGN.md 3.13.2's row forms, as 3.18.1 uses them).
@MainActor
package enum SettingsRow {
    /// A label row: a 13 pt Bold label over a 14 pt value (`metaText` for a placeholder), an optional 12.5 pt line
    /// under it, a leading avatar or symbol, and a trailing link ("Edit", "Copy") on the label's baseline.
    case label(label: String, value: String, placeholder: Bool, line: String?, leading: NSView?, link: (String, Selector)?, monospaced: Bool)
    /// A switch row: the title in 15 pt, an optional line under it, and Slack's toggle (`FormToggle`) trailing.
    case toggle(title: String, line: String?, isOn: Bool, action: Selector?)
    /// An action row: an optional 15 pt leading symbol and the title in 14 pt `link`.
    case action(symbol: SymbolName?, title: String, action: Selector)
}

/// A content card of the Settings tab ([C67]): `cardBackground`, radius 12, a 1 pt `hairline` edge, rows with 16 pt
/// side insets and hairlines between them inset 16 pt; a read-only card ends with "Only admins can change this.".
package final class SettingsCardView: FormSurfaceView {
    /// The card holding `rows`, sending its controls' actions to `target`, read-only or not.
    package init(rows: [SettingsRow], target: AnyObject?, readOnly: Bool) {
        super.init(fill: .cardBackground, edge: .hairline, radius: 12)
        let stack = FormKit.column([], spacing: 0)
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let rule = HairlineView()
                let holder = NSView()
                holder.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(rule)
                NSLayoutConstraint.activate([
                    holder.heightAnchor.constraint(equalToConstant: 1),
                    rule.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 16),
                    rule.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -16),
                    rule.topAnchor.constraint(equalTo: holder.topAnchor),
                ])
                stack.addArrangedSubview(holder)
            }
            stack.addArrangedSubview(Self.view(of: row, target: target))
        }
        if readOnly {
            let line = FormKit.label(FormsCopy.onlyAdmins, font: FormKit.helpFont, ink: .metaText)
            let holder = NSView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 16),
                line.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor, constant: -16),
                line.topAnchor.constraint(equalTo: holder.topAnchor),
                line.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -12),
            ])
            stack.addArrangedSubview(holder)
        }
        FormKit.fillWidth(stack)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// Cards are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The view of one row.
    private static func view(of row: SettingsRow, target: AnyObject?) -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        switch row {
        case .label(let label, let value, let placeholder, let line, let leading, let link, let monospaced):
            let title = FormKit.label(label, font: FormKit.fieldLabelFont, ink: .bodyText)
            let valueFont = monospaced ? FabricFont.font(size: 12.5, weight: .regular, design: .monospaced) : FormKit.bodyFont
            let shown = FormKit.label(value, font: valueFont, ink: placeholder ? .metaText : .bodyText, lines: 3)
            var lines: [NSView] = [title, shown]
            if let line {
                lines.append(FormKit.label(line, font: FormKit.helpFont, ink: .metaText, lines: 2))
            }
            let text = FormKit.column(lines, spacing: 2)
            text.setCustomSpacing(4, after: title)
            view.addSubview(text)
            var leadingAnchor = view.leadingAnchor
            var inset: CGFloat = 16
            if let leading {
                view.addSubview(leading)
                NSLayoutConstraint.activate([
                    leading.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                    leading.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                ])
                leadingAnchor = leading.trailingAnchor
                inset = 12
            }
            NSLayoutConstraint.activate([
                view.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
                text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
                text.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
                text.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            ])
            if let (title: linkTitle, action) = link.map({ (title: $0.0, action: $0.1) }) {
                let button = LinkButton(title: linkTitle)
                button.target = target
                button.action = action
                view.addSubview(button)
                NSLayoutConstraint.activate([
                    button.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
                    button.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
                    text.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -12),
                ])
            } else {
                text.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16).isActive = true
            }
            view.setAccessibilityElement(true)
            view.setAccessibilityLabel([label, value, line].compactMap { $0 }.joined(separator: ", "))
        case .toggle(let title, let line, let isOn, let action):
            let toggle = FormToggle()
            toggle.state = isOn ? .on : .off
            toggle.target = target
            toggle.action = action
            toggle.isEnabled = action != nil
            toggle.translatesAutoresizingMaskIntoConstraints = false
            toggle.setAccessibilityLabel(title)
            let titleLabel = FormKit.label(title, font: FormKit.bodyFont, ink: .bodyText)
            let text = FormKit.column([titleLabel] + [line.map { FormKit.label($0, font: FormKit.helpFont, ink: .metaText, lines: 2) }].compactMap { $0 }, spacing: 2)
            view.addSubview(text)
            view.addSubview(toggle)
            NSLayoutConstraint.activate([
                view.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                text.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                text.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
                text.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
                text.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -12),
                toggle.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
                toggle.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            ])
        case .action(let symbol, let title, let action):
            let button = LinkButton(title: title, size: 14, weight: .regular)
            button.target = target
            button.action = action
            var views: [NSView] = []
            if let symbol {
                views.append(FormKit.symbol(symbol, size: 15, ink: .link))
            }
            views.append(button)
            let row = FormKit.row(views, spacing: 8)
            view.addSubview(row)
            NSLayoutConstraint.activate([
                view.heightAnchor.constraint(equalToConstant: 44),
                row.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                row.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            ])
        }
        return view
    }
}

/// A text link drawn as Slack's "Edit": 13 pt Semibold in `link`, no bezel.
package final class LinkButton: NSButton {
    /// A link reading `title`.
    package init(title: String, size: CGFloat = 13, weight: FontWeight = .bold) {
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        translatesAutoresizingMaskIntoConstraints = false
        attributedTitle = NSAttributedString(
            string: title, attributes: [.font: FabricFont.font(size: size, weight: weight, design: .standard), .foregroundColor: FabricColor.color(.link)])
        setAccessibilityLabel(title)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    /// Links are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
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
        case .invited: "Since They Were Invited"
        case .joined: "Since They Joined"
        case .shared: "Everything"
        case .worldReadable: "Anyone, Even Without Joining"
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

/// The Settings tab of a room's details (DESIGN.md 3.18, Slack's channel details Settings tab
/// `channel-management/022`, `028`): the groups General, Access, History, Encryption and Advanced as white (light) or
/// graphite (dark) cards on the sheet's grey body with no heading over them, each row a 15 pt Bold label over its
/// value in 15 pt with a 13 pt Bold Edit at the trailing end;
/// an Edit opens a stacked sheet with Cancel and Save Changes. An account not offered room settings sees every value
/// with no Edit, and each card ends "Only admins can change this.".
///
/// ```swift
/// let tab = RoomSettingsTabController(model: model, roomName: "Design Review")
/// ```
package final class RoomSettingsTabController: NSViewController {
    /// The model.
    package let model: RoomSettingsModel
    /// The column of groups.
    private let column = FormKit.column([], spacing: 16)
    /// Follows the model.
    private var follower: FormFollower?
    /// The state last drawn.
    private var drawn: RoomSettingsState?
    /// The stacked sheet shown, if any.
    package private(set) var editSheet: FormSheetController?

    /// The tab over `model`.
    package init(model: RoomSettingsModel) {
        self.model = model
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
        let wash = FormSurfaceView(fill: .tileFill, edge: nil, radius: 0)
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
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: 16),
            column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24),
            column.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 24),
            column.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -24),
        ])
        /* The host places the tab by frame; these give it a size of its own to fit a window to. */
        for minimum in [root.widthAnchor.constraint(greaterThanOrEqualToConstant: 360), root.heightAnchor.constraint(greaterThanOrEqualToConstant: 320)] {
            minimum.priority = .defaultHigh
            minimum.isActive = true
        }
        view = root
    }

    /// Follows the model.
    override package func viewDidLoad() {
        super.viewDidLoad()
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

    /// Whether the account may change the settings.
    private var editable: Bool {
        model.changeAvailability == .offered
    }

    /// Draws `state`: the groups, and the alert of a question.
    private func draw(_ state: RoomSettingsState) {
        guard state != drawn else {
            return
        }
        drawn = state
        switch state {
        case .editing(let settings), .confirmingEncryption(let settings), .confirmingGuestsOff(let settings):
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
            editSheet = nil
            /* The model's settings hold what was applied; the result stays until the next change dismisses it, so the
               model is never moved from inside this tracked application. */
            show(model.settingsShown, failure: failed.map(RoomCopy.result))
        }
    }

    /// Lays out the groups for `settings`, with `failure` at the foot of the first card when a save was refused.
    private func show(_ settings: RoomSettings, failure: String?) {
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let readOnly = !editable
        let edit: (Selector) -> (String, Selector)? = { readOnly ? nil : (FormsCopy.edit, $0) }
        let avatar = AvatarView(side: 48, surface: .card)
        avatar.show(.roomMonogram(roomID: model.room.rawValue, name: settings.name))
        avatar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([avatar.widthAnchor.constraint(equalToConstant: 48), avatar.heightAnchor.constraint(equalToConstant: 48)])
        let general: [SettingsRow] = [
            .label(label: FormsCopy.nameLabel, value: settings.name, placeholder: false, line: nil, leading: avatar, link: edit(#selector(editName)), monospaced: false),
            .label(
                label: FormsCopy.topicLabel, value: settings.topic.isEmpty ? FormsCopy.addATopic : settings.topic, placeholder: settings.topic.isEmpty, line: nil,
                leading: nil, link: edit(#selector(editTopic)), monospaced: false),
        ]
        let access: [SettingsRow] = [
            .label(
                label: FormsCopy.whoCanJoin, value: SettingsWords.joinRule(settings.joinRule), placeholder: false, line: SettingsWords.joinRuleLine(settings.joinRule),
                leading: nil, link: edit(#selector(editJoinRule)), monospaced: false),
            .toggle(title: FormsCopy.allowGuests, line: FormsCopy.allowGuestsLine, isOn: settings.guests == .allowed, action: readOnly ? nil : #selector(guestsToggled(_:))),
        ]
        let history: [SettingsRow] = [
            .label(
                label: FormsCopy.newMembersCanRead, value: SettingsWords.history(settings.history), placeholder: false,
                line: SettingsWords.historyFooter(settings.history, encrypted: settings.encrypted), leading: nil, link: edit(#selector(editHistory)),
                monospaced: false)
        ]
        var encryption: [SettingsRow]
        if settings.encrypted {
            encryption = [
                .label(
                    label: FormsCopy.encryption, value: FormsCopy.encryptedLine, placeholder: false, line: FormsCopy.encryptionFixed,
                    leading: FormKit.symbol(.checkmarkShield, size: 14, weight: .medium, ink: .bodyText), link: nil, monospaced: false)
            ]
        } else {
            encryption = [
                .label(
                    label: FormsCopy.encryption, value: FormsCopy.notEncrypted, placeholder: false, line: nil,
                    leading: FormKit.symbol(.shieldSlash, size: 14, weight: .medium, ink: .bodyText), link: nil, monospaced: false)
            ]
            if !readOnly {
                encryption.append(.action(symbol: .checkmarkShield, title: FormsCopy.turnOnEncryption, action: #selector(turnOnEncryption)))
            }
        }
        let advanced: [SettingsRow] = [
            .label(
                label: FormsCopy.internalID, value: model.room.rawValue, placeholder: false, line: nil, leading: nil, link: (FormsCopy.copy, #selector(copyID)),
                monospaced: true)
        ]
        let groups: [(String, [SettingsRow], Bool)] = [
            (FormsCopy.settingsGroups[0], general, readOnly), (FormsCopy.settingsGroups[1], access, readOnly), (FormsCopy.settingsGroups[2], history, readOnly),
            (FormsCopy.settingsGroups[3], encryption, readOnly && !settings.encrypted), (FormsCopy.settingsGroups[7], advanced, false),
        ]
        for (index, (title, rows, cardReadOnly)) in groups.enumerated() {
            /* Slack's details cards carry no heading above them (`channel-management/022`): the group's name is the
               card's accessibility label, which VoiceOver reads, and never drawn. */
            let card = SettingsCardView(rows: rows, target: self, readOnly: cardReadOnly)
            card.setAccessibilityElement(true)
            card.setAccessibilityRole(.group)
            card.setAccessibilityLabel(title)
            var views: [NSView] = [card]
            if index == 0, let failure {
                views.append(FormWeatherLine(failure))
            }
            let group = FormKit.column(views, spacing: 6)
            card.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
            column.addArrangedSubview(group)
            group.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        if case .confirmingEncryption = model.state {
            askEncryption(settings)
        }
        if case .confirmingGuestsOff = model.state {
            askGuestsOff()
        }
    }

    /// Opens `sheet` stacked over the tab, the last save's result dismissed.
    private func open(_ sheet: FormSheetController) {
        model.dismiss()
        editSheet = sheet
        sheet.onCancel = { [weak self, weak sheet] in
            if let sheet {
                self?.dismiss(sheet)
            }
            self?.editSheet = nil
        }
        if FormKit.window(of: view) != nil {
            presentAsSheet(sheet)
        }
    }

    /// Edit on the Name row.
    @objc package func editName() {
        open(SettingsEditSheet(model: model, kind: .name))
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

    /// The Allow Guests switch changed: the change is saved at once (a guest is asked first).
    @objc private func guestsToggled(_ sender: NSButton) {
        model.dismiss()
        var draft = model.settingsShown
        draft = draft.with(guests: sender.state == .on ? .allowed : .notAllowed)
        model.save(draft)
    }

    /// Turn On Encryption….
    @objc private func turnOnEncryption() {
        model.dismiss()
        model.save(model.settingsShown.with(encrypted: true))
    }

    /// Copy on Internal ID.
    @objc private func copyID() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.room.rawValue, forType: .string)
    }

    /// The Turn On Encryption alert ([C68]): Turn On first as the default, then Cancel; nothing is destructive.
    package static func encryptionAlert(name: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Turn On Encryption for \u{201C}\(name)\u{201D}?"
        alert.informativeText = "Once it's on, encryption can't be turned off. Link previews stop for new messages."
        alert.addButton(withTitle: "Turn On")
        alert.addButton(withTitle: FormsCopy.cancel)
        return alert
    }

    /// The Stop Allowing Guests alert: Stop Allowing Guests first and destructive with no Return, Cancel the default.
    package static func guestsOffAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = GuestCopy.stopAllowingGuestsTitle
        alert.informativeText = GuestCopy.stopAllowingGuestsBody
        let stop = alert.addButton(withTitle: GuestCopy.stopAllowingGuestsButton)
        stop.hasDestructiveAction = true
        stop.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: FormsCopy.cancel)
        cancel.keyEquivalent = "\r"
        return alert
    }

    /// Asks before switching encryption on.
    private func askEncryption(_ settings: RoomSettings) {
        present(Self.encryptionAlert(name: settings.name)) { [weak self] confirmed in
            confirmed ? self?.model.confirmEncryption() : self?.model.declineEncryption()
        }
    }

    /// Asks a guest before it keeps guests out.
    private func askGuestsOff() {
        present(Self.guestsOffAlert()) { [weak self] confirmed in
            confirmed ? self?.model.confirmGuestsOff() : self?.model.declineGuestsOff()
        }
    }

    /// Shows `alert` on the tab's window, answering whether the first button was chosen.
    private func present(_ alert: NSAlert, answer: @escaping @MainActor (Bool) -> Void) {
        guard let window = FormKit.window(of: view) else {
            return
        }
        alert.beginSheetModal(for: window) { response in
            answer(response == .alertFirstButtonReturn)
        }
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
/// something changed and saves the section in one change.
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
    /// The settings being edited.
    package private(set) var draft: RoomSettings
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
    /// Chooses the photo's file: the system's open panel for one file, nil when cancelled (FabricUI does not import
    /// UniformTypeIdentifiers, BB 1.1, so the panel cannot filter by type); tests answer with a file.
    package var choosePhotoFile: @MainActor () -> URL? = SettingsEditSheet.photoFromPanel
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

    /// A sheet editing `kind` of `model`'s settings.
    package init(model: RoomSettingsModel, kind: Kind) {
        self.model = model
        self.kind = kind
        draft = model.settingsShown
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
    }

    /// Builds the sheet for the draft.
    private func build() {
        let cancel = FormKit.dialogButton(FormsCopy.cancel, style: .outlined)
        cancel.target = self
        cancel.action = #selector(cancelPressed)
        let save = FormKit.dialogButton(FormsCopy.saveChanges, style: .green)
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
            width = 420
            let avatar = AvatarView(side: 96, surface: .card)
            avatar.show(chosenImage().map(AvatarContent.photo) ?? .roomMonogram(roomID: model.room.rawValue, name: draft.name))
            avatar.translatesAutoresizingMaskIntoConstraints = false
            let photo = NSView()
            photo.translatesAutoresizingMaskIntoConstraints = false
            let editPhoto = FormKit.button(FormsCopy.edit, style: .smallOutlined, height: 22)
            editPhoto.target = self
            editPhoto.action = #selector(editPhotoPressed(_:))
            editPhotoButton = editPhoto
            photo.addSubview(avatar)
            photo.addSubview(editPhoto)
            NSLayoutConstraint.activate([
                avatar.widthAnchor.constraint(equalToConstant: 96),
                avatar.heightAnchor.constraint(equalToConstant: 96),
                avatar.centerXAnchor.constraint(equalTo: photo.centerXAnchor),
                avatar.topAnchor.constraint(equalTo: photo.topAnchor),
                editPhoto.centerXAnchor.constraint(equalTo: photo.centerXAnchor),
                editPhoto.centerYAnchor.constraint(equalTo: avatar.bottomAnchor),
                photo.bottomAnchor.constraint(equalTo: editPhoto.bottomAnchor),
            ])
            let field = FormTextBox(text: draft.name, placeholder: FormsCopy.namePlaceholder)
            field.onChange = { [weak self] text in self?.changed(self?.draft.with(name: text)) }
            box = field
            first = field.field
            let column = FormKit.column([FormKit.label(FormsCopy.nameLabel, font: FormKit.fieldLabelFont, ink: .bodyText), field], spacing: 8)
            FormKit.fillWidth(column)
            body = [photo] + [photoProblem.map { FormWeatherLine($0) }].compactMap(\.self) + [column]
        case .topic:
            title = "Edit Topic"
            width = 420
            let field = FormTextBox(text: draft.topic, placeholder: FormsCopy.topicPlaceholder, lines: 3)
            field.onChange = { [weak self] text in self?.changed(self?.draft.with(topic: text)) }
            box = field
            first = field.field
            let column = FormKit.column([FormKit.label(FormsCopy.topicLabel, font: FormKit.fieldLabelFont, ink: .bodyText), field], spacing: 8)
            FormKit.fillWidth(column)
            body = [column]
        case .joinRule:
            title = "Who Can Join"
            width = 520
            let rules = joinRules
            let rows = rules.enumerated().map { index, rule in
                let row = FormChoiceRow(
                    title: SettingsWords.joinRule(rule), line: SettingsWords.joinRuleLine(rule), selected: rule == draft.joinRule, target: self,
                    action: #selector(rulePressed(_:)))
                row.radio.tag = index
                return row
            }
            body = [FormKit.column(rows, spacing: 10)]
        case .history:
            title = "Who Can Read History"
            width = 420
            let choices: [RoomHistory] = [.invited, .joined, .shared, .worldReadable]
            let rows = choices.enumerated().map { index, history in
                let row = FormChoiceRow(title: SettingsWords.history(history), line: nil, selected: history == draft.history, target: self, action: #selector(historyPressed(_:)))
                row.radio.tag = index
                return row
            }
            body = [FormKit.column(rows, spacing: 8)]
            if let footer = SettingsWords.historyFooter(draft.history, encrypted: draft.encrypted) {
                body.append(FormKit.label(footer, font: FormKit.helpFont, ink: .metaText, lines: 2))
            }
        }
        save.isEnabled = hasChanges
        show(FormSheetView(width: width, title: title, body: body, buttons: [cancel, save]), firstResponder: first)
    }

    /// Whether the sheet holds something to save: a changed setting or a chosen photo.
    private var hasChanges: Bool {
        draft != model.settingsShown || photo != .unchanged
    }

    /// The file the system's open panel gives for one file, nil when cancelled or when it is not an image AppKit reads.
    private static func photoFromPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else {
            return nil
        }
        return panel.url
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

    /// The picture of the chosen photo, nil while none is chosen.
    private func chosenImage() -> CGImage? {
        guard case .choose = photo else {
            return nil
        }
        return chosenPicture
    }

    /// The photo's Edit menu (3.18.2): Choose Photo…, which opens the image panel.
    package func photoMenu() -> NSMenu {
        let menu = NSMenu()
        let choose = NSMenuItem(title: FormsCopy.choosePhoto, action: #selector(choosePhotoChosen), keyEquivalent: "")
        choose.target = self
        menu.addItem(choose)
        return menu
    }

    /// The photo's Edit was pressed: its menu opens under it.
    @objc private func editPhotoPressed(_ sender: NSButton) {
        showMenu(photoMenu(), sender)
    }

    /// Choose Photo… was chosen: the chosen image shows in the avatar and Save Changes saves it with the name.
    @objc private func choosePhotoChosen() {
        guard let file = choosePhotoFile() else {
            return
        }
        keepTypedName()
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
        keepTypedName()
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
    private func keepTypedName() {
        if kind == .name, let box {
            draft = draft.with(name: box.text)
        }
    }

    /// The rules Who Can Join lists, the same list whichever row is chosen: those for the rule the room has, so its
    /// space rows and an unrecognised rule stay and the person can click back to the rule they started from.
    package var joinRules: [RoomJoinRule] {
        model.pickableJoinRules(current: model.settingsShown.joinRule)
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

    /// Save Changes was pressed: the section's change is saved and the sheet closes.
    @objc private func savePressed() {
        model.dismiss()
        model.save(draft, photo: photo)
        cancel()
    }
}

extension RoomSettings {
    /// These settings with `name`.
    package func with(name: String) -> RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: guests)
    }

    /// These settings with `topic`.
    package func with(topic: String) -> RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: guests)
    }

    /// These settings with `joinRule`.
    package func with(joinRule: RoomJoinRule) -> RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: guests)
    }

    /// These settings with `history`.
    package func with(history: RoomHistory) -> RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: guests)
    }

    /// These settings with `encrypted`.
    package func with(encrypted: Bool) -> RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: guests)
    }

    /// These settings with `guests`.
    package func with(guests: RoomGuests) -> RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: guests)
    }
}
