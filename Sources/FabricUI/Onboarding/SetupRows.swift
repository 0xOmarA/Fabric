internal import AppKit
internal import FabricComponents
internal import FabricMedia
internal import FabricPresentation

/// Builds the column's rows for one page: a view per part, each at the size and in the colour its part says.
struct SetupRowBuilder {
    /// The page.
    let page: SetupPage
    /// The column's width: 400 pt, or less on a narrower page.
    let width: CGFloat
    /// The title's width: 600 pt, or less on a narrower page.
    let titleWidth: CGFloat
    /// The appearance colours resolve in.
    let appearance: DesignAppearance
    /// The display options' contrast.
    let contrast: ContrastSetting
    /// Step 1's app icon.
    let appIcon: NSImage?
    /// The page view, which keeps the fields and targets.
    let host: SetupPageView

    /// The rows top to bottom, with their gaps: the header, the title and body, the page's parts with `primary` after
    /// its input (before the "OR" divider and the provider buttons, as Slack's Continue sits under its field, or last when
    /// nothing follows it), and `leading` at the foot.
    func rows(primary: SetupPrimaryButton? = nil, leading: SetupQuietButton? = nil) -> [SetupRow] {
        if page.layout != .centred {
            return stepRows(primary: primary, leading: leading)
        }
        var rows: [SetupRow] = page.header == .none ? [] : [header]
        if let kicker = page.kicker {
            rows.append(kickerRow(SetupText.plain(kicker, font: SetupText.kickerFont, colour: .metaText, alignment: .center)))
        }
        rows.append(titleRow)
        if let body = page.body {
            rows.append(textRow(.body, SetupText.body(body), lines: body.lineLimit))
        }
        let centresStatus = page.parts.contains { if case .grantCode = $0 { true } else { false } }
        let spins = page.footer.trailing?.isRunning != true
        var parts: [SetupRow] = page.parts.compactMap { part in
            if case .notice(let notice) = part {
                return page.reservedStatusLine == nil
                    ? SetupNoticeRow.row(notice, centred: centresStatus, spins: spins, host: host)
                    : nil
            }
            return row(part)
        }
        // The password field keeps the room of its one-line refusal while it has nothing to say, so a wrong password's
        // line arrives without moving Forgot Password? or Continue (B-74); a longer refusal still takes its lines.
        // (Without a reserved status line every part is one row, so the part's index is its row's.)
        if page.reservedStatusLine == nil,
            let password = page.parts.firstIndex(where: { if case .field(let field) = $0 { field.id == .password } else { false } }),
            !page.parts.dropFirst(password + 1).prefix(1).contains(where: { if case .notice = $0 { true } else { false } })
        {
            parts.insert(SetupRow(kind: .fieldLine, height: InlineNoticeView.fieldLineHeight, views: []) { _ in }, at: password + 1)
        }
        if let status = page.reservedStatusLine {
            let refusal = SetupNoticeRow.row(.refusal(status), centred: centresStatus, host: host)
            let waiting = SetupNoticeRow.row(.done(AuthCopy.signingIn), centred: centresStatus, host: host)
            let notice = page.notice.map { SetupNoticeRow.row($0, centred: centresStatus, spins: spins, host: host) }
            parts.append(refusal.reservingSpace(for: waiting).reservingSpace(for: notice))
        }
        if let primary {
            let row = SetupRow(kind: .primary, height: SetupPrimaryButton.height, views: [primary]) { frame in
                primary.frame = frame
            }
            let lastInput = parts.lastIndex { $0.kind.isInput }
            let after = lastInput.flatMap { input in parts[input...].firstIndex { $0.kind.followsPrimary } }
            parts.insert(row, at: after ?? parts.endIndex)
        }
        rows += parts
        if let leading {
            rows.append(SetupInlineRows.aligned(.leading, view: leading, size: leading.titleSize, alignment: .center, place: leading.place(titleFrame:)))
        }
        return rows
    }

    /// An onboarding step's rows (`SetupLayout.step`), Slack's step (`states/012`): the kicker, the title and the lead at
    /// the leading edge, the parts but the methods at the column's width, and one row of buttons under them at the
    /// leading edge: the primary, the methods as Slack's outlined step buttons, then the leading button.
    private func stepRows(primary: SetupPrimaryButton?, leading: SetupQuietButton?) -> [SetupRow] {
        var rows: [SetupRow] = []
        if let kicker = page.kicker {
            rows.append(kickerRow(SetupText.plain(kicker, font: SetupText.kickerFont, colour: .metaText, alignment: .left)))
        }
        let sheet = page.layout == .sheet
        let title = sheet ? SetupLabel(SetupText.sheetTitle(page.title), lines: 0) : SetupLabel(SetupText.title(page.title, fitting: width, alignment: .left), lines: 2)
        readAsTitle(title)
        let titleHeight = title.height(forWidth: width)
        rows.append(SetupRow(kind: .title, height: titleHeight, views: [title]) { frame in title.frame = frame })
        if let body = page.body {
            rows.append(textRow(.body, sheet ? SetupText.sheetBody(body) : SetupText.stepBody(body), lines: 0))
        }
        var methods: [SetupMethodButton] = []
        let spins = page.footer.trailing?.isRunning != true
        for part in page.parts {
            if case .method(let method) = part {
                methods.append(stepMethodButton(method))
            } else if case .recoveryKey(let key) = part {
                rows.append(recoveryKeyRow(key, leadingAligned: true))
            } else if case .notice(let notice) = part {
                if page.reservedStatusLine == nil {
                    rows.append(SetupNoticeRow.row(notice, centred: false, spins: spins, host: host))
                }
            } else {
                rows.append(row(part))
            }
        }
        if let status = page.reservedStatusLine {
            let slot = SetupNoticeRow.row(.done(status), centred: false, host: host)
            let notice = page.notice.map { SetupNoticeRow.row($0, centred: false, spins: spins, host: host) }
            rows.append(slot.reservingSpace(for: notice))
        }
        let buttons: [NSButton] = (primary.map { [$0] } ?? []) + methods
        if sheet, !buttons.isEmpty || leading != nil {
            rows.append(sheetButtonRow(buttons, leading: leading))
        } else if !buttons.isEmpty || leading != nil {
            rows.append(buttonRow(buttons, leading: leading))
        }
        return rows
    }

    /// A sheet page's buttons on one row at the trailing edge, as a Settings sheet's footer: Cancel (the leading
    /// button), then the methods, then the compact primary, Return's default, last.
    private func sheetButtonRow(_ buttons: [NSButton], leading: SetupQuietButton?) -> SetupRow {
        let height = SetupPrimaryButton.sheet.height
        var actions: [SetupActionSlot] = []
        if let leading {
            actions.append(SetupActionSlot(view: leading, size: leading.titleSize, gap: 0) { leading.place(titleFrame: $0) })
        }
        let ordered = buttons.filter { !($0 is SetupPrimaryButton) } + buttons.filter { $0 is SetupPrimaryButton }
        for button in ordered {
            let size = if let primary = button as? SetupPrimaryButton {
                CGSize(width: min(primary.sheetWidth, width), height: height)
            } else {
                CGSize(width: min(button.frame.width, width), height: button.frame.height)
            }
            actions.append(SetupActionSlot(view: button, size: size, gap: 12) { button.frame = $0 })
        }
        return SetupDecorativeRows.actions(actions, width: width, lineHeight: height, trailing: true)
    }

    /// A method as Slack's outlined step button, as wide as its content.
    private func stepMethodButton(_ method: SetupMethod) -> SetupMethodButton {
        let stepWidth = min(SetupMethodButton.stepWidth(of: method), width)
        let button = host.methodButton(
            method, titleSize: SetupMethodButton.stepTitleSize(for: method), width: stepWidth,
            cornerRadius: SetupMethodButton.step.radius, edgeLine: SetupMethodButton.step.edge)
        button.frame.size = CGSize(width: stepWidth, height: button.fittedHeight)
        return button
    }

    /// The primary and secondary actions, followed by the quiet step action.
    private func buttonRow(_ buttons: [NSButton], leading: SetupQuietButton?) -> SetupRow {
        var actions = buttons.map { button -> SetupActionSlot in
            let size = if let primary = button as? SetupPrimaryButton {
                CGSize(width: min(primary.stepWidth, width), height: SetupPrimaryButton.height)
            } else {
                button.frame.size
            }
            return SetupActionSlot(view: button, size: size, gap: SetupDecorativeRows.stepActionGap) { button.frame = $0 }
        }
        if let leading {
            let inset = ((leading.titleSize.width - leading.attributedTitle.size().width) / 2).rounded()
            actions.append(SetupActionSlot(view: leading, size: leading.titleSize, gap: SetupDecorativeRows.stepSkipGap - inset) {
                leading.place(titleFrame: $0)
            })
        }
        return SetupDecorativeRows.actions(actions, width: width, lineHeight: SetupPrimaryButton.height)
    }

    // MARK: Header and text

    /// The header, Slack's brand mark at the page's top (`states/001`: 30 pt tall, centred 38 pt down): the app icon at
    /// 36 pt (its tile, inside the icon's margin, 30 pt), the server's 30 pt tile or the success mark, centred.
    private var header: SetupRow {
        let view: NSView
        let side: CGFloat
        switch page.header {
        case .appIcon:
            view = SetupDecorativeRows.headingImage(appIcon, scales: true)
            side = SetupDecorativeRows.appIconSide
        case .serverTile(let server):
            view = SetupTileView(server: server, side: SetupTileView.headerSide)
            side = SetupTileView.headerSide
        case .success:
            let image = FabricSymbol.image(SymbolUse(.checkmarkCircleFill, SetupDecorativeRows.successPointSize))
            view = SetupDecorativeRows.headingImage(image, tint: FabricColor.color(.primaryGreen))
            side = SetupDecorativeRows.successSide
        case .none:
            view = SetupDecorativeRows.headingImage(nil)
            side = 0
        }
        view.setVoiceOverElement(page.header.isNamed)
        if case .serverTile(let server) = page.header {
            view.setAccessibilityRole(.image)
            view.setAccessibilityLabel(server.name)
        }
        return SetupDecorativeRows.header(view, side: side)
    }

    /// The title: Slack's headline, as wide as `titleWidth` and centred on the column, which it may overhang.
    private var titleRow: SetupRow {
        let label = SetupLabel(SetupText.title(page.title, fitting: titleWidth), lines: 2)
        readAsTitle(label)
        let size = CGSize(width: titleWidth, height: label.height(forWidth: titleWidth))
        return SetupInlineRows.aligned(.title, view: label, size: size, alignment: .center)
    }

    /// Makes `label`, the page's title, read as a heading (DESIGN.md 3.32.4: every sheet's title), so VoiceOver's heading
    /// keys reach it, with the kicker after the title ("Get Notified, Step 3 of 3", 3.23).
    private func readAsTitle(_ label: SetupLabel) {
        label.setVoiceOverHeading()
        if page.kicker != nil {
            label.setVoiceOverLabel(SetupPageView.spokenTitle(of: page))
        }
    }

    /// The kicker ("Step 2 of 3") over the title: drawn, and read with the title rather than before it (3.23).
    private func kickerRow(_ text: NSAttributedString) -> SetupRow {
        let row = textRow(.kicker, text, lines: 1)
        for case let label as SetupLabel in row.views {
            label.hideFromVoiceOver()
        }
        return row
    }

    /// A row of wrapping text the column's width.
    private func textRow(_ kind: SetupRowKind, _ text: NSAttributedString, lines: Int) -> SetupRow {
        let label = SetupLabel(text, lines: lines)
        let height = label.height(forWidth: width)
        return SetupRow(kind: kind, height: height, views: [label]) { frame in
            label.frame = frame
        }
    }

    // MARK: Parts

    /// The row of one part.
    private func row(_ part: SetupPart) -> SetupRow {
        switch part {
        case .field(let field): return fieldRow(field)
        case .regionPopUp(let region): return popUpRow(region)
        case .trailingLink(let link): return linkRow(.trailingLink, link, alignment: .right)
        case .centredLink(let link): return linkRow(.centredLink, link, alignment: .center)
        case .divider: return dividerRow
        case .method(let method): return methodRow(method)
        case .createAccount(let link, let leadIn): return createAccountRow(link, leadIn: leadIn)
        case .otherOptions(let links): return otherOptionsRow(links)
        case .otherOption(let link): return linkRow(.other, link, alignment: .center)
        case .line(let line): return lineRow(line)
        case .notice(let notice): return SetupNoticeRow.row(notice, centred: false, host: host)
        case .qrCode(let payload, let address): return qrRow(payload, address: address)
        case .grantCode(let code): return textRow(.grantCode, SetupText.grantCode(code), lines: 1)
        case .spinner: return spinnerRow
        case .agreement(let agreement): return agreementRow(agreement)
        case .checkbox(let checkbox): return checkboxRow(checkbox)
        case .recoveryKey(let key): return recoveryKeyRow(key)
        }
    }

    /// A text field in Slack's 46 pt box at the column's width (`states/002`), its corners Slack's step radius on an
    /// onboarding step, with its suffix in Bold straight after what it holds where the field has one (`states/004`). The field is the page view's own, kept across pages, so only what
    /// differs is set: a field being edited keeps its editing. Its placeholder, in Slack's 18 pt `metaText`, is its
    /// accessibility label (3.22.2), set on the field and on its cell, which is the element VoiceOver reads.
    private func fieldRow(_ field: SetupField) -> SetupRow {
        let box = host.fieldBox(for: field)
        let view = box.field
        let alignment: NSTextAlignment
        let font: NSFont
        switch field.kind {
        case .code:
            font = FabricFont.font(.recoveryKey)
            alignment = .center
        case .text:
            font = SetupText.fieldFont
            alignment = .natural
        case .secure:
            font = SetupText.secureFieldFont
            alignment = .natural
        }
        if view.placeholderAttributedString?.string != field.placeholder {
            view.placeholderAttributedString = SetupText.plain(field.placeholder, font: SetupText.fieldFont, colour: .metaText, alignment: alignment)
        }
        view.setAccessibilityLabel(field.placeholder)
        view.cell?.setAccessibilityLabel(field.placeholder)
        if view.isEnabled == page.isBusy {
            view.isEnabled = !page.isBusy
        }
        if view.textColor != FabricColor.color(.nameText) {
            view.textColor = FabricColor.color(.nameText)
        }
        if view.font != font {
            view.font = font
        }
        if view.alignment != alignment {
            view.alignment = alignment
        }
        if view.contentType != field.contentType {
            view.contentType = field.contentType
        }
        box.suffix = field.suffix
        box.cornerRadius = page.layout == .step ? SetupFieldBox.stepRadius : SetupFieldBox.radius
        switch field.id {
        case .userName, .password, .newPassword, .verifyPassword:
            let title = field.id == .newPassword ? "New password" : field.placeholder
            let label = SetupLabel(SetupText.plain(title, font: SetupText.fieldLineFont, colour: .nameText, alignment: .natural), lines: 1)
            let titleHeight = FabricMetric[.space24]
            return SetupRow(kind: .field, height: SetupFieldBox.height + titleHeight, views: [label, box]) { frame in
                label.frame = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: titleHeight)
                box.frame = CGRect(x: frame.minX, y: frame.minY + titleHeight, width: frame.width, height: SetupFieldBox.height)
                    .insetBy(dx: -SetupFieldBox.outset, dy: -SetupFieldBox.outset)
            }
        default:
            break
        }
        return SetupRow(kind: .field, height: SetupFieldBox.height, views: [box]) { frame in
            box.frame = frame.insetBy(dx: -SetupFieldBox.outset, dy: -SetupFieldBox.outset)
        }
    }

    /// The region pop-up under a field that reads as a phone number, in Slack's select (`SetupSelectBox`): the page
    /// view's one pop-up of every country, showing `region`, or "Choose a Country or Region" while none is chosen.
    private func popUpRow(_ region: PhoneRegion?) -> SetupRow {
        let select = host.regionSelect(showing: region)
        if select.popUp.isEnabled == page.isBusy {
            select.popUp.isEnabled = !page.isBusy
            select.needsLayout = true
        }
        return SetupRow(kind: .popUp, height: SetupFieldBox.height, views: [select]) { frame in
            select.frame = frame.insetBy(dx: -SetupFieldBox.outset, dy: -SetupFieldBox.outset)
        }
    }

    /// A 15 pt link button aligned in the column.
    private func linkRow(_ kind: SetupRowKind, _ link: SetupLink, alignment: NSTextAlignment) -> SetupRow {
        let button = linkButton(link, font: SetupText.linkFont)
        return SetupInlineRows.aligned(kind, view: button, size: button.intrinsicContentSize, alignment: alignment)
    }

    /// A borderless button whose title is drawn in `link`, disabled in `metaText`.
    private func linkButton(_ link: SetupLink, font: NSFont) -> ContentLinkButton {
        let button = ContentLinkButton(title: link.title, font: font, ink: .fixed(link.isEnabled ? .link : .metaText))
        button.contrast = contrast
        button.isEnabled = link.isEnabled
        button.setAccessibilityHelp(link.hint)
        host.bind(button, to: link.action)
        return button
    }

    /// The "OR" divider, Slack's (`states/002`): the word in 16 pt capitals in `nameText`, a hairline on each side
    /// running to the column's edges, 20 pt from the word. VoiceOver reads the word as written ("or").
    private var dividerRow: SetupRow {
        let shown = SetupCopy.or.uppercased(with: Locale.current)
        let word = SetupLabel(SetupText.plain(shown, font: SetupText.dividerFont, colour: .nameText, alignment: .center), lines: 1)
        word.setAccessibilityValue(SetupCopy.or)
        word.setVoiceOverLabel(SetupCopy.or)
        let contrast = contrast
        return SetupDecorativeRows.divider(word, in: width) { appearance in
            FabricColor.resolved(.hairline, in: DesignAppearance(appearance, contrast: contrast)).color
        }
    }

    /// A method button the column's width, its title at the size every method of the page fits at (a narrow page steps
    /// them down together), 44 pt tall unless its title has to wrap.
    private func methodRow(_ method: SetupMethod) -> SetupRow {
        let size = SetupMethodButton.titleSize(for: page.methods, width: width)
        let button = host.methodButton(method, titleSize: size, width: width)
        return SetupRow(kind: .method, height: button.fittedHeight, views: [button]) { frame in
            button.frame = frame
        }
    }

    /// "New to example.org?" and Create Account… on one centred line, or each centred on its own line when the column
    /// is too narrow for both (the main window's list pane).
    private func createAccountRow(_ link: SetupLink, leadIn: String) -> SetupRow {
        let label = SetupLabel(SetupText.plain(leadIn, font: SetupText.lineFont, colour: .metaText, alignment: .center), lines: 2)
        let button = linkButton(link, font: SetupText.linkEmphasisFont)
        return SetupInlineRows.registration(label, link: button, width: width)
    }

    /// The "Other Sign-In Options" pull-down: 13 pt `link` with a 9 pt chevron, its menu the uncommon ways in. A
    /// borderless button that pops its menu under itself, with the pop-up button's role.
    private func otherOptionsRow(_ links: [SetupLink]) -> SetupRow {
        let menu = NSMenu()
        for link in links {
            let item = NSMenuItem(title: link.title, action: nil, keyEquivalent: "")
            item.isEnabled = link.isEnabled
            host.bind(item, to: link.action)
            menu.addItem(item)
        }
        let button = ContentLinkButton(title: SetupCopy.otherOptions, font: SetupText.linkFont, trailingSymbol: SymbolUse(.chevronDown, SetupInlineRows.menuChevron, .semibold))
        button.contrast = contrast
        button.menu = menu
        button.isEnabled = !page.isBusy
        button.setVoiceOverRole(.popUpButton)
        button.setVoiceOverLabel(SetupCopy.otherOptions)
        host.bindMenu(button, menu: menu)
        return SetupInlineRows.aligned(.other, view: button, size: button.intrinsicContentSize, alignment: .center)
    }

    /// A 13 pt `metaText` line aligned as its link is.
    private func lineRow(_ line: SetupLine) -> SetupRow {
        let alignment: NSTextAlignment =
            switch line.alignment {
            case .centre: .center
            case .trailing: .right
            case .leading: .left
            }
        return textRow(.line, SetupText.plain(line.text, font: SetupText.lineFont, colour: .metaText, alignment: alignment), lines: 0)
    }

    /// The QR code at 200 pt in a 224 pt white rounded square, with a 1 pt `controlEdge` in dark; both smaller in a
    /// column narrower than the square.
    private func qrRow(_ payload: String, address: String) -> SetupRow {
        let contrast = contrast
        let plate = DeviceGrantCodeView(payload: Data(payload.utf8), label: SetupCopy.qrLabel(address)) { native in
            let appearance = DesignAppearance(native, contrast: contrast)
            let dark = appearance == .dark || appearance == .highContrastDark
            let fill = FabricColor.resolved(.onPrimary, in: appearance).color
            let edge = dark ? FabricColor.resolved(.controlEdge, in: appearance).color : nil
            return (fill, edge)
        }
        return SetupQRDisclosure(plate: plate).row()
    }

    /// Slack's 16 pt spinner in `metaText`, centred.
    private var spinnerRow: SetupRow {
        let side = SetupSpinner.pageSide
        let spinner = SetupSpinner(side: side, colour: .metaText, contrast: contrast, motion: host.motion)
        return SetupInlineRows.aligned(.spinner, view: spinner, size: CGSize(width: side, height: side), alignment: .center)
    }

    /// A terms row: Slack's checkbox "I agree to the", which ticks the policy (`toggleAgreement`), and the policy's name
    /// 4 pt after it as a 15 pt link on the same line, which opens the policy.
    private func agreementRow(_ agreement: SetupAgreement) -> SetupRow {
        let box = checkboxButton(title: SetupCopy.agreePrefix, isOn: agreement.isAgreed)
        host.bind(box, to: .toggleAgreement(agreement.index))
        let link = linkButton(SetupLink(agreement.policyName, action: .learnMore(agreement.url)), font: SetupText.lineFont)
        return SetupInlineRows.agreement(box, link: link)
    }

    /// Slack's checkbox (`SetupCheckboxButton`) at the column's leading edge.
    private func checkboxRow(_ checkbox: SetupCheckbox) -> SetupRow {
        let box = checkboxButton(title: checkbox.title, isOn: checkbox.isOn)
        host.bind(box, to: checkbox.action)
        return SetupInlineRows.aligned(.checkbox, view: box, size: box.intrinsicContentSize, alignment: .left)
    }

    /// Slack's checkbox titled `title`, disabled while the page is busy, taking the focus only as the page's Keyboard
    /// Navigation reading allows.
    private func checkboxButton(title: String, isOn: Bool) -> SetupCheckboxButton {
        let box = SetupCheckboxButton(title: title, isOn: isOn, contrast: contrast)
        box.isEnabled = !page.isBusy
        box.keyboardNavigation = { [weak host = host] in host?.keyboardNavigation() ?? NSApp.isFullKeyboardAccessEnabled }
        return box
    }

    /// The shared key face above its existing compact Copy and Save to File actions.
    private func recoveryKeyRow(_ key: String, leadingAligned: Bool = false) -> SetupRow {
        let contrast = contrast
        let plate = RecoveryKeyCardView(key: key, description: SetupCopy.recoveryKeyLabel) { appearance in
            RecoveryKeyPalette.palette(in: appearance, contrast: contrast)
        }
        let copy = stepMethodButton(SetupMethod(SetupCopy.copyKey, image: .symbol(.docOnDoc), action: .copyRecoveryKey))
        let save = stepMethodButton(SetupMethod(SetupCopy.saveKey, image: .symbol(.squareAndArrowDown), action: .saveRecoveryKey))
        return plate.row(copy: copy, save: save, width: width, gap: SetupDecorativeRows.stepActionGap, leadingAligned: leadingAligned)
    }
}

extension SetupHeader {
    /// Whether VoiceOver reads the header: the server's tile reads the server's name; the symbols are decorative.
    var isNamed: Bool {
        if case .serverTile = self {
            return true
        }
        return false
    }
}

extension SetupField {
    /// The field's content type, for AutoFill.
    var contentType: NSTextContentType? {
        switch id {
        case .server, .account, .userName: .username
        case .password: .password
        case .newPassword, .verifyPassword: .newPassword
        case .signInCode, .code, .lastGroup: .oneTimeCode
        case .guestName, .registrationToken, .recoveryKey: nil
        case .resetContact, .emailAddress: .emailAddress
        case .phoneNumber: .telephoneNumber
        }
    }
}

/// The region pop-up's menu (DESIGN 3.22.2, 3.22.5): every country Foundation knows (a two-letter ISO 3166-1 region
/// that belongs to a larger region and contains none, so "World", "Europe" and "European Union" are not offered), by
/// its name in the Mac's language, sorted; and the chosen one selected.
@MainActor
enum SetupRegions {
    /// Each country's code and name, sorted by name.
    static func all(in locale: Locale = .current) -> [(code: String, name: String)] {
        Locale.Region.isoRegions
            .filter { $0.identifier.count == 2 && $0.containingRegion != nil && $0.subRegions.isEmpty }
            .map { (code: $0.identifier, name: locale.localizedString(forRegionCode: $0.identifier) ?? $0.identifier) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Selects `region` in `popUp`; with none, a first item "Choose a Country or Region" shows until one is chosen. A
    /// region the menu lacks is added under its code, so the pop-up always shows what a typed number is sent with.
    static func select(_ region: PhoneRegion?, in popUp: NSPopUpButton) {
        let placeholder = popUp.itemArray.first { $0.representedObject == nil }
        guard let region else {
            if placeholder == nil {
                popUp.insertItem(withTitle: SetupCopy.chooseRegion, at: 0)
            }
            popUp.selectItem(at: 0)
            return
        }
        if let placeholder {
            popUp.menu?.removeItem(placeholder)
        }
        if let item = popUp.itemArray.first(where: { $0.representedObject as? String == region.code }) {
            if popUp.selectedItem !== item {
                popUp.select(item)
            }
            return
        }
        popUp.addItem(withTitle: region.code)
        popUp.lastItem?.representedObject = region.code
        popUp.select(popUp.lastItem)
    }
}

/// Shows the complete code at its scan size, outside the scrollable instructions.
private final class SetupQRDisclosure: NSView {
    private let button = ContentButton(title: "Show QR Code", style: .outlined)
    private let code: DeviceGrantCodeView
    private var codeCard: HealthDetailSurface?

    init(plate: DeviceGrantCodeView) {
        code = plate
        super.init(frame: .zero)
        button.setVoiceOverLabel(button.title)
        button.target = self
        button.action = #selector(showCode)
        addSubview(button)
    }

    required init?(coder: NSCoder) { nil }

    func row() -> SetupRow {
        let size = button.intrinsicContentSize
        return SetupRow(kind: .qrCode, height: size.height, views: [self]) { frame in
            self.frame = frame
            let width = min(size.width, frame.width)
            self.button.frame = CGRect(x: (frame.width - width) / 2, y: 0, width: width, height: frame.height)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        codeCard?.close()
        super.viewWillMove(toWindow: newWindow)
    }

    @objc private func showCode() {
        guard codeCard == nil, let window = FormKit.window(of: self), let host = window.contentView else { return }
        let side = QRCodeMetrics.deviceGrantSide
        let inset = FabricMetric[.space12]
        let plate = NSView(frame: CGRect(x: 0, y: 0, width: HealthDetailSurface.width, height: side + 2 * inset))
        code.frame = CGRect(x: (plate.bounds.width - side) / 2, y: inset, width: side, height: side)
        code.autoresizingMask = [.minXMargin, .maxXMargin]
        plate.addSubview(code)
        let controller = NSViewController()
        controller.view = plate
        let card = HealthLinesView.makeDetailSurface(content: controller, label: "Sign-in QR code") { [weak self] _ in
            self?.codeCard = nil
        }
        code.code.setAccessibilityElement(true)
        code.code.setAccessibilityRole(.image)
        card.card.setAccessibilityChildren([code.code])
        codeCard = card
        card.mount(in: window, over: host, beside: host.convert(button.bounds, from: button), fallbackFocus: button)
    }
}
