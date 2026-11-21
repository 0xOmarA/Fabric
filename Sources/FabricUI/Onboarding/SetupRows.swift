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
    /// The page view, which keeps the fields, the targets and the fills.
    let host: SetupPageView

    /// The rows top to bottom, with their gaps: the header, the title and body, the page's parts with `primary` after
    /// its input (before the "OR" divider and the provider buttons, as Slack's Continue sits under its field, or last when
    /// nothing follows it), and `leading` at the foot.
    func rows(primary: SetupPrimaryButton? = nil, leading: SetupQuietButton? = nil) -> [SetupRow] {
        if page.layout == .step {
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
        var parts = page.parts.map { part in
            if case .notice(let notice) = part {
                return SetupNoticeRow.row(notice, centred: centresStatus, spins: spins, host: host)
            }
            return row(part)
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
            let size = leading.titleSize
            rows.append(
                SetupRow(kind: .leading, height: size.height, views: [leading]) { frame in
                    leading.place(titleFrame: CGRect(x: (frame.midX - size.width / 2).rounded(), y: frame.minY, width: size.width, height: size.height))
                })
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
        let title = SetupLabel(SetupText.title(page.title, fitting: width, alignment: .left), lines: 2)
        readAsTitle(title)
        let titleHeight = title.height(forWidth: width)
        rows.append(SetupRow(kind: .title, height: titleHeight, views: [title]) { frame in title.frame = frame })
        if let body = page.body {
            rows.append(textRow(.body, SetupText.stepBody(body), lines: 0))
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
        if !buttons.isEmpty || leading != nil {
            rows.append(buttonRow(buttons, leading: leading))
        }
        return rows
    }

    /// A method as Slack's outlined step button, as wide as its content.
    private func stepMethodButton(_ method: SetupMethod) -> SetupMethodButton {
        let stepWidth = min(SetupMethodButton.stepWidth(of: method), width)
        let button = host.methodButton(
            method, titleSize: SetupMethodButton.titleSizes.first ?? SetupText.stepSkipFont.pointSize, width: stepWidth,
            cornerRadius: SetupMethodButton.step.radius, edgeLine: SetupMethodButton.step.edge)
        button.frame.size = CGSize(width: stepWidth, height: button.fittedHeight)
        return button
    }

    /// The space between two buttons of a step's row (gallery `02-desktop-onboarding/05`: Next to Copy Invite Link).
    static let stepButtonGap: CGFloat = 20
    /// How far the leading button's title starts after the button before it (gallery `02-desktop-onboarding/05`: "Skip
    /// this step" 55 pt after Copy Invite Link).
    static let stepSkipGap: CGFloat = 55

    /// The step's button row: `buttons` (the primary at its step width, then the methods) left to right from the leading
    /// edge, 20 pt apart, then `leading`'s title 55 pt after the last, each centred on the row's 44 pt line; a button
    /// that would pass the column's end starts a new line 12 pt under.
    private func buttonRow(_ buttons: [NSButton], leading: SetupQuietButton?) -> SetupRow {
        var sizes = buttons.map { button -> CGSize in
            if let primary = button as? SetupPrimaryButton {
                return CGSize(width: min(primary.stepWidth, width), height: SetupPrimaryButton.height)
            }
            return button.frame.size
        }
        var all: [NSView] = buttons
        var gaps = Array(repeating: Self.stepButtonGap, count: buttons.count)
        if let leading {
            all.append(leading)
            let titleInset = ((leading.titleSize.width - leading.attributedTitle.size().width) / 2).rounded()
            gaps.append(Self.stepSkipGap - titleInset)
            sizes.append(leading.titleSize)
        }
        let lineHeight = SetupPrimaryButton.height
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var line: CGFloat = 0
        for (index, size) in sizes.enumerated() {
            let gap = index == 0 ? 0 : gaps[index]
            if index > 0, x + gap + size.width > width {
                x = 0
                line += 1
            } else {
                x += gap
            }
            origins.append(CGPoint(x: x, y: line * (lineHeight + 12) + ((lineHeight - size.height) / 2).rounded()))
            x += size.width
        }
        let height = (line + 1) * lineHeight + line * 12
        return SetupRow(kind: .buttons, height: height, views: all) { frame in
            for (view, (origin, size)) in zip(all, zip(origins, sizes)) {
                let placement = CGRect(x: frame.minX + origin.x, y: frame.minY + origin.y, width: size.width, height: size.height)
                if let quiet = view as? SetupQuietButton {
                    quiet.place(titleFrame: placement)
                } else {
                    view.frame = placement
                }
            }
        }
    }

    // MARK: Header and text

    /// The header, Slack's brand mark at the page's top (`states/001`: 30 pt tall, centred 38 pt down): the app icon at
    /// 36 pt (its tile, inside the icon's margin, 30 pt), the server's 30 pt tile or the success mark, centred.
    private var header: SetupRow {
        let view: NSView
        let side: CGFloat
        switch page.header {
        case .appIcon:
            let image = NSImageView()
            image.image = appIcon
            image.imageScaling = .scaleProportionallyUpOrDown
            view = image
            side = 36
        case .serverTile(let server):
            view = SetupTileView(server: server, side: SetupTileView.headerSide)
            side = SetupTileView.headerSide
        case .success:
            let image = NSImageView()
            image.image = FabricSymbol.image(SymbolUse(.checkmarkCircleFill, SetupText.headerSymbolSize))
            image.contentTintColor = FabricColor.color(.primaryGreen)
            image.imageScaling = .scaleNone
            view = image
            side = SetupText.headerSymbolSide
        case .none:
            view = NSView()
            side = 0
        }
        view.setVoiceOverElement(page.header.isNamed)
        if case .serverTile(let server) = page.header {
            view.setAccessibilityRole(.image)
            view.setAccessibilityLabel(server.name)
        }
        return SetupRow(kind: .header, height: side, views: [view]) { frame in
            view.frame = CGRect(x: frame.midX - side / 2, y: frame.minY, width: side, height: side)
        }
    }

    /// The title: Slack's headline, as wide as `titleWidth` and centred on the column, which it may overhang.
    private var titleRow: SetupRow {
        let label = SetupLabel(SetupText.title(page.title, fitting: titleWidth), lines: 2)
        readAsTitle(label)
        let height = label.height(forWidth: titleWidth)
        let titleWidth = titleWidth
        return SetupRow(kind: .title, height: height, views: [label]) { frame in
            label.frame = CGRect(x: (frame.midX - titleWidth / 2).rounded(), y: frame.minY, width: titleWidth, height: height)
        }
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
        let size = button.intrinsicContentSize
        return SetupRow(kind: kind, height: size.height, views: [button]) { frame in
            let x: CGFloat =
                switch alignment {
                case .right: frame.maxX - size.width
                case .center: frame.midX - size.width / 2
                default: frame.minX
                }
            button.frame = CGRect(x: x.rounded(), y: frame.minY, width: size.width, height: size.height)
        }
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
        let left = NSView()
        let right = NSView()
        host.fill(left, with: .hairline)
        host.fill(right, with: .hairline)
        let wordWidth = word.fittingWidth
        let height = word.height(forWidth: wordWidth)
        return SetupRow(kind: .divider, height: height, views: [left, word, right]) { frame in
            word.frame = CGRect(x: (frame.midX - wordWidth / 2).rounded(), y: frame.minY, width: wordWidth, height: height)
            let lineY = (frame.midY).rounded()
            left.frame = CGRect(x: frame.minX, y: lineY, width: word.frame.minX - 20 - frame.minX, height: 1)
            right.frame = CGRect(x: word.frame.maxX + 20, y: lineY, width: frame.maxX - word.frame.maxX - 20, height: 1)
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
        let size = button.intrinsicContentSize
        let labelWidth = min(label.fittingWidth, width)
        let labelHeight = label.height(forWidth: labelWidth)
        let oneLine = labelWidth + 2 + size.width <= width
        let height = oneLine ? max(size.height, labelHeight) : labelHeight + size.height
        return SetupRow(kind: .createAccount, height: height, views: [label, button]) { frame in
            if oneLine {
                let x = (frame.midX - (labelWidth + 2 + size.width) / 2).rounded()
                label.frame = CGRect(x: x, y: frame.minY + (height - labelHeight) / 2, width: labelWidth, height: labelHeight)
                button.frame = CGRect(x: x + labelWidth + 2, y: frame.minY + (height - size.height) / 2, width: size.width, height: size.height)
            } else {
                label.frame = CGRect(x: (frame.midX - labelWidth / 2).rounded(), y: frame.minY, width: labelWidth, height: labelHeight)
                button.frame = CGRect(x: (frame.midX - min(size.width, frame.width) / 2).rounded(), y: frame.minY + labelHeight, width: min(size.width, frame.width), height: size.height)
            }
        }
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
        let button = ContentLinkButton(title: SetupCopy.otherOptions, font: SetupText.linkFont, trailingSymbol: SymbolUse(.chevronDown, 9, .semibold))
        button.contrast = contrast
        button.menu = menu
        button.isEnabled = !page.isBusy
        button.setVoiceOverRole(.popUpButton)
        button.setVoiceOverLabel(SetupCopy.otherOptions)
        host.bindMenu(button, menu: menu)
        let size = button.intrinsicContentSize
        return SetupRow(kind: .other, height: size.height, views: [button]) { frame in
            button.frame = CGRect(x: (frame.midX - size.width / 2).rounded(), y: frame.minY, width: size.width, height: size.height)
        }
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
        let side = min(QRCodeMetrics.deviceGrantSide, width)
        return SetupRow(kind: .qrCode, height: side, views: [plate]) { frame in
            plate.frame = CGRect(x: (frame.midX - side / 2).rounded(), y: frame.minY, width: side, height: side)
        }
    }

    /// Slack's 16 pt spinner in `metaText`, centred.
    private var spinnerRow: SetupRow {
        let side = SetupSpinner.pageSide
        let spinner = SetupSpinner(side: side, colour: .metaText, contrast: contrast, motion: host.motion)
        return SetupRow(kind: .spinner, height: side, views: [spinner]) { frame in
            spinner.frame = CGRect(x: (frame.midX - side / 2).rounded(), y: frame.minY, width: side, height: side)
        }
    }

    /// A terms row: Slack's checkbox "I agree to the", which ticks the policy (`toggleAgreement`), and the policy's name
    /// 4 pt after it as a 15 pt link on the same line, which opens the policy.
    private func agreementRow(_ agreement: SetupAgreement) -> SetupRow {
        let box = checkboxButton(title: SetupCopy.agreePrefix, isOn: agreement.isAgreed)
        host.bind(box, to: .toggleAgreement(agreement.index))
        let link = linkButton(SetupLink(agreement.policyName, action: .learnMore(agreement.url)), font: SetupText.lineFont)
        let linkSize = link.intrinsicContentSize
        let boxSize = box.intrinsicContentSize
        return SetupRow(kind: .checkbox, height: boxSize.height, views: [box, link]) { frame in
            box.frame = CGRect(origin: CGPoint(x: frame.minX, y: frame.minY), size: boxSize)
            link.frame = CGRect(origin: CGPoint(x: box.frame.maxX + 4, y: (frame.minY + (boxSize.height - linkSize.height) / 2).rounded()), size: linkSize)
        }
    }

    /// Slack's checkbox (`SetupCheckboxButton`) at the column's leading edge.
    private func checkboxRow(_ checkbox: SetupCheckbox) -> SetupRow {
        let box = checkboxButton(title: checkbox.title, isOn: checkbox.isOn)
        host.bind(box, to: checkbox.action)
        let size = box.intrinsicContentSize
        return SetupRow(kind: .checkbox, height: size.height, views: [box]) { frame in
            box.frame = CGRect(origin: CGPoint(x: frame.minX, y: frame.minY), size: size)
        }
    }

    /// Slack's checkbox titled `title`, disabled while the page is busy, taking the focus only as the page's Keyboard
    /// Navigation reading allows.
    private func checkboxButton(title: String, isOn: Bool) -> SetupCheckboxButton {
        let box = SetupCheckboxButton(title: title, isOn: isOn, contrast: contrast)
        box.isEnabled = !page.isBusy
        box.keyboardNavigation = { [weak host = host] in host?.keyboardNavigation() ?? NSApp.isFullKeyboardAccessEnabled }
        return box
    }

    /// The recovery key in groups of four on a `tileFill` plate, with Copy and Save to File… under it as Slack's outlined
    /// step buttons (gallery `02-desktop-onboarding/05`'s "Copy Invite Link": 44 pt, its title in 18 pt Bold, radius 8,
    /// a 1 pt `controlEdge`), 20 pt apart as the buttons of a step's row: centred on a sign-in page, at the leading edge
    /// when `leadingAligned` (an onboarding step).
    private func recoveryKeyRow(_ key: String, leadingAligned: Bool = false) -> SetupRow {
        let plate = SetupColumnView()
        host.fill(plate, with: .tileFill)
        plate.layer?.cornerRadius = 8
        plate.layer?.cornerCurve = .continuous
        let text = SetupLabel(SetupText.plain(key, font: FabricFont.font(.recoveryKey), colour: .nameText, alignment: .center), lines: 2)
        text.setVoiceOverLabel(SetupCopy.recoveryKeyLabel)
        plate.addSubview(text)
        let copy = stepMethodButton(SetupMethod(SetupCopy.copyKey, action: .copyRecoveryKey))
        let save = stepMethodButton(SetupMethod(SetupCopy.saveKey, action: .saveRecoveryKey))
        let gap = Self.stepButtonGap
        let textHeight = text.height(forWidth: width - 32)
        let plateHeight = textHeight + 28
        let buttonHeight = max(copy.frame.height, save.frame.height)
        return SetupRow(kind: .recoveryKey, height: plateHeight + 16 + buttonHeight, views: [plate, copy, save]) { frame in
            plate.frame = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: plateHeight)
            text.frame = CGRect(x: 16, y: 14, width: frame.width - 32, height: textHeight)
            let copySize = copy.frame.size
            let saveSize = save.frame.size
            let x = leadingAligned ? frame.minX : (frame.midX - (copySize.width + gap + saveSize.width) / 2).rounded()
            copy.frame = CGRect(origin: CGPoint(x: x, y: plate.frame.maxY + 16), size: copySize)
            save.frame = CGRect(origin: CGPoint(x: x + copySize.width + gap, y: plate.frame.maxY + 16), size: saveSize)
        }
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
