public import AppKit

/// The profile's shared scroll body, laid out as Slack's profile pane (`p-r_member_profile`).
nonisolated package enum ProfileDocumentMetrics {
    /// How far a text field's words sit inside its frame, taken off each field's origin.
    package static let fieldInset: CGFloat = 2
    /// The side padding of each of the pane's sections.
    package static let paneInset = PersonPictureTokens.profileInset
    /// Space above the profile picture.
    package static let photoTop: CGFloat = 16
    /// The largest photo.
    package static let photoMaximum: CGFloat = 176
    /// The photo's corners.
    package static let photoRadius = PersonPictureTokens.profileRadius
    /// The photo's action sits this far in from the photo's top and trailing edges.
    package static let photoActionInset: CGFloat = 8
    /// Space from the photo to the top of the name's line.
    package static let nameGap: CGFloat = 12
    /// The name's line height.
    package static let nameLine: CGFloat = 27.5
    /// Space from the name's line to the first identity line.
    package static let identityGap: CGFloat = 12
    /// An identity line's height.
    package static let line: CGFloat = 22.5
    /// The presence line's block, its glyph lowered inside it.
    package static let presenceBlock: CGFloat = 24.4
    /// Space under each identity block.
    package static let lineGap: CGFloat = 8
    /// The identity glyphs' side.
    package static let glyphSide: CGFloat = 20
    /// Presence and local time share the same text edge beside their 20 pt glyphs.
    package static let identityTextGap: CGFloat = 8
    /// Space from the last identity line to the buttons.
    package static let actionGap: CGFloat = 20
    /// The buttons row's own inset inside the section.
    package static let actionInset: CGFloat = 2
    /// The buttons' height and the overflow's side.
    package static let actionHeight: CGFloat = 36
    /// Space between buttons.
    package static let actionSpacing: CGFloat = 8
    /// A section's padding above and below its content.
    package static let sectionPadding: CGFloat = 16
    /// The last section's padding below its content.
    package static let lastSectionPadding: CGFloat = 24
    /// The rule between sections.
    package static let rule: CGFloat = 1
    /// A section caption's line.
    package static let captionLine: CGFloat = 22.5
    /// A contact row's glyph tile.
    package static let tileSize = CGSize(width: 36, height: 37)
    /// The tile's corners.
    package static let tileRadius: CGFloat = 4
    /// The glyph inside the tile.
    package static let tileGlyphOrigin = CGPoint(x: 8, y: 7)
    /// The contact row's words start this far in.
    package static let contactText: CGFloat = 44
    package static let contactLabelLine: CGFloat = 16.25
    /// The contact row's value line starts this far under the row's top.
    package static let contactValueTop: CGFloat = 16.25
    /// The contact row's height.
    package static let contactRow: CGFloat = 46.75
    /// Initial document proposal before it is placed in a clip view.
    package static let initialSize = CGSize(width: 400, height: 800)
    package static let shortPanePortrait: CGFloat = 120
    package static let inlinePortrait: CGFloat = 80
    /// Keep the name readable when the panel is tall and narrow.
    package static let minimumNameWidth: CGFloat = 176

    /// Keep a stable portrait while the photo loads. Leave most of a short
    /// panel for the person's identity, actions and shared conversations.
    package static func portraitSide(width: CGFloat, visibleHeight: CGFloat?) -> CGFloat {
        let side = max(min(photoMaximum, width - 2 * paneInset), 0)
        guard let visibleHeight, visibleHeight > 0 else { return side }
        return min(side, max(shortPanePortrait, (visibleHeight / 4).rounded()))
    }
}

/// The profile identity, commands and sections shared by a side panel and a page.
open class ProfileDocument: FlippedProgrammaticView {
    private typealias M = ProfileDocumentMetrics
    /// How the pane presents the person's presence.
    package enum PresenceLook: Equatable {
        /// No mark next to the text.
        case none
        /// An online dot.
        case online
        /// An away outline.
        case away
    }

    /// A main profile action or its square overflow.
    package struct ActionSlot {
        /// A native control or split action.
        package let view: NSView
        /// The fixed-width overflow slot.
        package let overflow: Bool

        /// Uses the measured width of the action's role.
        package init(_ view: NSView, overflow: Bool) {
            self.view = view
            self.overflow = overflow
        }
    }

    /// The body uses the inset of its host panel or sheet.
    package let inset: CGFloat
    /// The person picture shares the same identity and resolution logic as other surfaces.
    package let photo: PersonPictureView
    /// The panel's available height before reserving a scroll button. The
    /// picture should not change layout as that button appears or disappears.
    package var panelHeight: CGFloat?
    /// The name.
    package let name: NSTextField
    /// A separate trailing slot keeps the verification seal visible when the name truncates.
    package let nameMark = NSImageView()
    /// The selectable user ID, the contact section's value.
    package let userID: NSTextField
    /// The presence text beside the mark.
    package let presence: NSTextField
    /// The optional status.
    package let status: NSTextField
    /// The time label after the clock.
    package let localTime: NSTextField
    /// The current read failure, where one was reported.
    package let serverStatus: NSTextField
    /// The clock is decorative; the time label is the accessible element.
    package let clock = NSImageView()
    /// The contact section's caption.
    package let contactCaption: NSTextField
    package let contactLabel: NSTextField
    package let contactGlyph = NSImageView()
    /// The tile behind the contact row's glyph.
    private let contactTile = CALayer()
    /// The presence disc or ring.
    private let presenceMark = CAShapeLayer()
    /// The current visible mark.
    private var presenceLook = PresenceLook.none
    /// The rules above the sections after the first.
    private var rules: [CALayer] = []
    /// The action over the photo's top trailing corner, if any.
    package var photoAction: NSView? {
        didSet { replace(oldValue, with: photoAction) }
    }
    /// The action at the end of the name's line, if any.
    package var nameAction: NSView? {
        didSet { replace(oldValue, with: nameAction) }
    }
    /// The controls allowed by this profile.
    package var actionSlots: [ActionSlot] = []
    /// The visible detail sections, each under a rule after the contact section.
    package var sections: [DetailsSection] = []

    /// Installs the person picture and native identity labels once.
    package init(
        inset: CGFloat, photo: PersonPictureView, name: NSTextField, userID: NSTextField, presence: NSTextField,
        status: NSTextField, localTime: NSTextField, serverStatus: NSTextField, contactCaption: NSTextField, contactLabel: NSTextField
    ) {
        self.inset = inset
        self.photo = photo
        self.name = name
        self.userID = userID
        self.presence = presence
        self.status = status
        self.localTime = localTime
        self.serverStatus = serverStatus
        self.contactCaption = contactCaption
        self.contactLabel = contactLabel
        super.init(frame: CGRect(origin: .zero, size: ProfileDocumentMetrics.initialSize))
        wantsLayer = true
        nameMark.setAccessibilityElement(false)
        clock.setAccessibilityElement(false)
        clock.cell?.setAccessibilityElement(false)
        contactGlyph.setAccessibilityElement(false)
        contactGlyph.cell?.setAccessibilityElement(false)
        layer?.addSublayer(contactTile)
        contactTile.cornerRadius = ProfileDocumentMetrics.tileRadius
        contactTile.cornerCurve = .continuous
        for view in [photo, name, nameMark, presence, status, clock, localTime, serverStatus, contactCaption, contactGlyph, contactLabel, userID] as [NSView] {
            addSubview(view)
        }
        layer?.addSublayer(presenceMark)
    }

    /// Swaps an optional action view.
    private func replace(_ old: NSView?, with new: NSView?) {
        guard old !== new else { return }
        old?.removeFromSuperview()
        if let new { addSubview(new) }
        needsLayout = true
    }

    /// Updates the marker style before fitting the marked line.
    package func showPresence(_ look: PresenceLook, online: NSColor, away: NSColor) {
        presenceLook = look
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        presenceMark.fillColor = look == .online ? online.cgColor : nil
        presenceMark.strokeColor = look == .away ? away.cgColor : nil
        presenceMark.lineWidth = 1.5
        CATransaction.commit()
    }

    /// The rules' and the contact tile's colours.
    package func showSurfaces(rule: NSColor, tile: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rules.forEach { $0.backgroundColor = rule.cgColor }
        contactTile.backgroundColor = tile.cgColor
        CATransaction.commit()
        ruleColour = rule
    }

    /// The rules' colour, for rules made after it was set.
    private var ruleColour: NSColor?

    /// Keeps one rule per section boundary.
    private func fitRules(_ count: Int) {
        while rules.count > count { rules.removeLast().removeFromSuperlayer() }
        while rules.count < count {
            let rule = CALayer()
            rule.backgroundColor = ruleColour?.cgColor
            layer?.addSublayer(rule)
            rules.append(rule)
        }
    }

    /// Places `field` so its glyph box sits `top` pt into a line `line` pt tall from `y`.
    private func lineFrame(_ field: NSTextField, x: CGFloat, y: CGFloat, line: CGFloat, width: CGFloat) -> CGRect {
        let size = field.fittingSize
        return CGRect(x: x - ProfileDocumentMetrics.fieldInset, y: y + (line - size.height) / 2, width: max(min(width, ceil(size.width)), 0), height: size.height)
    }

    private func placePortrait(in rect: CGRect) {
        photo.pictureSize = .profile(availableWidth: rect.width + PersonPictureTokens.profileMargin)
        photo.frame = rect
        guard let photoAction else { return }
        let size = photoAction.fittingSize
        photoAction.frame = CGRect(
            x: rect.maxX - M.photoActionInset - size.width, y: rect.minY + M.photoActionInset, width: size.width, height: size.height)
    }

    /// Prefer a line break at the server boundary when both parts fit on
    /// their own. The label still holds one unmodified, selectable address.
    private func addressMeasure(available: CGFloat) -> CGFloat {
        let address = userID.attributedStringValue
        let inset = 2 * M.fieldInset
        guard address.size().width + inset > available else { return available }
        let colon = (address.string as NSString).range(of: ":")
        guard colon.location != NSNotFound else { return available }
        let length = NSMaxRange(colon)
        let handle = address.attributedSubstring(from: NSRange(location: 0, length: length)).size().width
        let server = address.attributedSubstring(from: NSRange(location: length, length: address.length - length)).size().width
        return handle >= server ? min(available, handle.rounded(.up) + inset) : available
    }

    /// Places every part at `width` when `apply`, and returns the height they take.
    package func layoutProfile(width: CGFloat, apply: Bool) -> CGFloat {
        let textWidth = max(width - 2 * inset, 0)
        let height = panelHeight ?? enclosingScrollView?.contentView.bounds.height
        // Expand the same arrangement from the shortest useful panel to a
        // full portrait. Switching stacks at a height breakpoint displaced
        // Message by more than a hundred points during a one-point resize.
        let expansion = min(1, max(0, ((height ?? 740) - 440) / 300))
        let padding = (M.sectionPadding * (1 + expansion) / 2).rounded()
        let beside = height != nil && textWidth >= M.inlinePortrait + M.sectionPadding + M.minimumNameWidth && photoAction == nil && nameAction == nil
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let portrait = (M.inlinePortrait + expansion * (M.photoMaximum - M.inlinePortrait)).rounded()
        let side = beside ? min(portrait, textWidth - M.sectionPadding - M.minimumNameWidth) : M.portraitSide(width: width, visibleHeight: height)
        let offset = beside ? side + M.sectionPadding : 0
        let start = inset + (rtl ? 0 : offset)
        let identityWidth = textWidth - offset
        var y = M.photoTop
        let photoX = beside ? (rtl ? width - inset - side : inset) : ((width - side) / 2).rounded()
        let photoFrame = CGRect(x: photoX, y: y, width: side, height: side)
        if apply { placePortrait(in: photoFrame) }
        let actionWidth = nameAction.map { $0.fittingSize.width + M.actionSpacing } ?? 0
        let markWidth = nameMark.image == nil ? 0 : nameMark.intrinsicContentSize.width + 4
        let textRoom = max(0, identityWidth - actionWidth - markWidth)
        let nameHeight = max(name.sizeThatFits(CGSize(width: textRoom, height: .greatestFiniteMagnitude)).height, 0)
        let nameLines = max(M.nameLine, nameHeight)
        let gap = beside ? M.identityGap / 2 : M.identityGap
        let identityHeight = nameLines + (presence.stringValue.isEmpty ? 0 : gap + M.presenceBlock)
        y = beside ? y + max(0, ((side - identityHeight) / 2).rounded()) : photoFrame.maxY + M.nameGap
        if apply {
            let nameWidth = nameHeight > M.nameLine ? textRoom : min(textRoom, ceil(name.fittingSize.width))
            name.frame = CGRect(x: start - M.fieldInset + (rtl ? textRoom - nameWidth + actionWidth + markWidth : 0),
                                y: y + (min(nameLines, M.nameLine) - min(nameHeight, M.nameLine)) / 2, width: nameWidth, height: nameHeight)
            if markWidth > 0 {
                let used = min(textRoom, ceil(name.attributedStringValue.size().width))
                let size = nameMark.intrinsicContentSize
                let x = rtl ? start + identityWidth - actionWidth - used - markWidth : start + used + 4
                nameMark.frame = CGRect(x: x, y: y + (M.nameLine - size.height) / 2, width: size.width, height: size.height)
            }
            if let edit = nameAction {
                let size = edit.fittingSize
                let x = rtl ? inset : inset + textWidth - size.width
                // The link's words sit a point higher in its frame than Slack's in its line.
                edit.frame = CGRect(x: x, y: y + (M.nameLine - size.height) / 2 + 1, width: size.width, height: size.height)
            }
        }
        y += nameLines + gap
        presence.isHidden = presence.stringValue.isEmpty
        presenceMark.isHidden = presence.isHidden || presenceLook == .none
        var lastBottom = y - gap
        if !presence.isHidden {
            if apply {
                let mark = presenceMark.isHidden ? 0 : M.glyphSide + M.identityTextGap
                var line = lineFrame(presence, x: start + mark, y: y, line: M.line, width: identityWidth - mark)
                if rtl { line.origin.x = start + identityWidth - mark - line.width + M.fieldInset }
                presence.frame = line
                if !presenceMark.isHidden {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    let glyph = CGRect(x: rtl ? start + identityWidth - M.glyphSide : start, y: y + (M.presenceBlock - M.glyphSide) / 2 + 0.2,
                                       width: M.glyphSide, height: M.glyphSide)
                    presenceMark.frame = glyph
                    let dot: CGFloat = presenceLook == .away ? 9 : 10
                    let path = CGMutablePath()
                    path.addEllipse(in: CGRect(x: (M.glyphSide - dot) / 2, y: (M.glyphSide - dot) / 2, width: dot, height: dot))
                    presenceMark.path = path
                    CATransaction.commit()
                }
            }
            lastBottom = y + M.presenceBlock
            y = lastBottom + M.lineGap
        }
        if beside {
            lastBottom = max(lastBottom, photoFrame.maxY)
            y = lastBottom + M.lineGap
        }
        status.isHidden = status.stringValue.isEmpty
        if !status.isHidden {
            let height = max(status.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height, M.line)
            if apply {
                status.frame = CGRect(x: inset - M.fieldInset, y: y, width: textWidth, height: height)
            }
            lastBottom = y + height
            y = lastBottom + M.lineGap
        } else if !presence.isHidden && !beside {
            // Slack keeps its empty status block's space under the presence.
            lastBottom += M.lineGap
            y = lastBottom + M.lineGap
        }
        localTime.isHidden = localTime.stringValue.isEmpty
        clock.isHidden = localTime.isHidden
        if !localTime.isHidden {
            if apply {
                clock.frame = CGRect(x: inset, y: y + (M.line - M.glyphSide) / 2, width: M.glyphSide, height: M.glyphSide)
                let x = inset + M.glyphSide + M.identityTextGap
                localTime.frame = lineFrame(localTime, x: x, y: y, line: M.line, width: inset + textWidth - x)
            }
            lastBottom = y + M.line
            y = lastBottom + M.lineGap
        }
        if !serverStatus.isHidden {
            let height = serverStatus.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
            if apply {
                serverStatus.frame = CGRect(x: inset - M.fieldInset, y: y, width: textWidth, height: height)
            }
            lastBottom = y + height
        }
        y = lastBottom
        if !actionSlots.isEmpty {
            y += M.actionGap
            let rowWidth = textWidth - 2 * M.actionInset
            let stretching = actionSlots.count { !$0.overflow }
            let fixed = CGFloat(actionSlots.count - stretching) * M.actionHeight
            let gaps = CGFloat(actionSlots.count - 1) * M.actionSpacing
            let shared = stretching == 0 ? 0 : max(((rowWidth - fixed - gaps) / CGFloat(stretching)).rounded(.down), 0)
            var x = inset + M.actionInset
            for slot in actionSlots {
                let slotWidth = slot.overflow ? M.actionHeight : shared
                if apply {
                    slot.view.frame = CGRect(x: x, y: y, width: slotWidth, height: M.actionHeight)
                }
                x += slotWidth + M.actionSpacing
            }
            y += M.actionHeight
        }
        // The contact section: the user ID in place of Slack's email.
        y += padding
        fitRules(1 + sections.count)
        var ruleIndex = 0
        func rule() {
            if apply {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                rules[ruleIndex].frame = CGRect(x: 0, y: y, width: width, height: M.rule)
                CATransaction.commit()
            }
            ruleIndex += 1
            y += M.rule
        }
        rule()
        y += padding
        if apply {
            contactCaption.frame = lineFrame(contactCaption, x: inset, y: y, line: M.captionLine, width: textWidth)
        }
        y += M.captionLine + padding
        // The profile is where readers can check the complete account ID.
        // Wrap the original selectable string without inserting any characters.
        let idWidth = addressMeasure(available: max(1, textWidth - M.contactText))
        let idHeight = userID.sizeThatFits(CGSize(width: idWidth, height: .greatestFiniteMagnitude)).height.rounded(.up)
        if apply {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            contactTile.frame = CGRect(origin: CGPoint(x: inset, y: y + 0.75), size: M.tileSize)
            CATransaction.commit()
            contactGlyph.frame = CGRect(
                x: inset + M.tileGlyphOrigin.x, y: y + 0.75 + M.tileGlyphOrigin.y, width: M.glyphSide, height: M.glyphSide)
            let x = inset + M.contactText
            contactLabel.frame = lineFrame(contactLabel, x: x, y: y, line: M.contactLabelLine, width: inset + textWidth - x)
            let top = y + M.contactValueTop + max(0, (M.line - idHeight) / 2)
            userID.frame = CGRect(x: x - M.fieldInset, y: top, width: idWidth, height: idHeight)
        }
        y += M.contactRow + max(0, idHeight - M.line)
        for section in sections {
            y += padding
            rule()
            y += padding
            // The rows' own inset puts their words on the pane's.
            let x = inset - DetailsRowMetrics.rowInset - M.fieldInset
            let height = section.height(forWidth: width - 2 * x)
            if apply {
                section.frame = CGRect(x: x, y: y, width: width - 2 * x, height: height)
            }
            y += height
        }
        return y + (sections.isEmpty ? M.lastSectionPadding : padding / 2)
    }
}
