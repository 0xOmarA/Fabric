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
    package static let photoMaximum = PersonPictureTokens.profileMaximum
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
    /// The presence words start this far after the glyph.
    package static let presenceTextGap: CGFloat = 4
    /// The local time's words start this far after the clock.
    package static let clockTextGap: CGFloat = 8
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
    /// A section caption's line, and the space under it.
    package static let captionLine: CGFloat = 22.5
    /// Space from a caption's line to its section's rows.
    package static let captionGap: CGFloat = 16
    /// A contact row's glyph tile.
    package static let tileSize = CGSize(width: 36, height: 37)
    /// The tile's corners.
    package static let tileRadius: CGFloat = 4
    /// The glyph inside the tile.
    package static let tileGlyphOrigin = CGPoint(x: 8, y: 7)
    /// The contact row's words start this far in.
    package static let contactText: CGFloat = 44
    /// The contact row's label line.
    package static let contactLabelLine: CGFloat = 16.25
    /// The contact row's value line starts this far under the row's top.
    package static let contactValueTop: CGFloat = 16.25
    /// The contact row's height.
    package static let contactRow: CGFloat = 46.75
    /// Initial document proposal before it is placed in a clip view.
    package static let initialSize = CGSize(width: 400, height: 800)
    /// A profile shown in less than this height keeps its portrait small, so the name, presence and the actions show
    /// without scrolling (A137).
    package static let shortPane: CGFloat = 560
    /// The portrait's side in a short pane.
    package static let shortPanePortrait: CGFloat = 120

    /// The portrait's side for `width` of pane shown `visibleHeight` tall.
    package static func portraitSide(width: CGFloat, visibleHeight: CGFloat?) -> CGFloat {
        let side = max(min(photoMaximum, width - 2 * paneInset), 0)
        guard let visibleHeight, visibleHeight > 0, visibleHeight < shortPane else {
            return side
        }
        return min(side, shortPanePortrait)
    }
}

/// The profile identity, commands and sections shared by a side panel and a page.
open class ProfileDocument: NSView {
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
    /// The contact row's label.
    package let contactLabel: NSTextField
    /// The contact row's glyph.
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
    /// Kept for hosts that still set it; the photo shows full size either way.
    package var compactPortrait = false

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

    /// Profile documents are installed in code.
    public required init?(coder: NSCoder) { nil }

    /// The page flows downward from the shared slot.
    override public var isFlipped: Bool { true }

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

    /// Places every part at `width` when `apply`, and returns the height they take.
    package func layoutProfile(width: CGFloat, apply: Bool) -> CGFloat {
        typealias M = ProfileDocumentMetrics
        let textWidth = max(width - 2 * inset, 0)
        let side = M.portraitSide(width: width, visibleHeight: enclosingScrollView?.contentView.bounds.height)
        var y = M.photoTop
        let photoFrame = CGRect(x: ((width - side) / 2).rounded(), y: y, width: side, height: side)
        if apply {
            photo.pictureSize = .profile(availableWidth: side + PersonPictureTokens.profileMargin)
            photo.frame = photoFrame
            if let photoAction {
                let size = photoAction.fittingSize
                photoAction.frame = CGRect(
                    x: photoFrame.maxX - M.photoActionInset - size.width, y: photoFrame.minY + M.photoActionInset, width: size.width, height: size.height)
            }
        }
        y = photoFrame.maxY + M.nameGap
        let actionWidth = nameAction.map { $0.fittingSize.width + M.actionSpacing } ?? 0
        let markWidth = nameMark.image == nil ? 0 : nameMark.intrinsicContentSize.width + 4
        let textRoom = max(0, textWidth - actionWidth - markWidth)
        let nameHeight = max(name.sizeThatFits(CGSize(width: textRoom, height: .greatestFiniteMagnitude)).height, 0)
        let nameLines = max(M.nameLine, nameHeight)
        if apply {
            let rtl = userInterfaceLayoutDirection == .rightToLeft
            let nameWidth = nameHeight > M.nameLine ? textRoom : min(textRoom, ceil(name.fittingSize.width))
            name.frame = CGRect(x: inset - M.fieldInset + (rtl ? textRoom - nameWidth + actionWidth + markWidth : 0),
                                y: y + (min(nameLines, M.nameLine) - min(nameHeight, M.nameLine)) / 2, width: nameWidth, height: nameHeight)
            if markWidth > 0 {
                let used = min(textRoom, ceil(name.attributedStringValue.size().width))
                let size = nameMark.intrinsicContentSize
                let x = rtl ? inset + textWidth - actionWidth - used - markWidth : inset + used + 4
                nameMark.frame = CGRect(x: x, y: y + (M.nameLine - size.height) / 2, width: size.width, height: size.height)
            }
            if let nameAction {
                let size = nameAction.fittingSize
                let x = rtl ? inset : inset + textWidth - size.width
                // The link's words sit a point higher in its frame than Slack's in its line.
                nameAction.frame = CGRect(x: x, y: y + (M.nameLine - size.height) / 2 + 1, width: size.width, height: size.height)
            }
        }
        y += nameLines + M.identityGap
        presence.isHidden = presence.stringValue.isEmpty
        presenceMark.isHidden = presence.isHidden || presenceLook == .none
        var lastBottom = y - M.identityGap
        if !presence.isHidden {
            let textX = inset + (presenceMark.isHidden ? 0 : M.glyphSide + M.presenceTextGap)
            if apply {
                presence.frame = lineFrame(presence, x: textX, y: y, line: M.line, width: inset + textWidth - textX)
                if !presenceMark.isHidden {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    let glyph = CGRect(x: inset, y: y + (M.presenceBlock - M.glyphSide) / 2 + 0.2, width: M.glyphSide, height: M.glyphSide)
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
        status.isHidden = status.stringValue.isEmpty
        if !status.isHidden {
            let height = max(status.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height, M.line)
            if apply {
                status.frame = CGRect(x: inset - M.fieldInset, y: y, width: textWidth, height: height)
            }
            lastBottom = y + height
            y = lastBottom + M.lineGap
        } else if !presence.isHidden {
            // Slack keeps its empty status block's space under the presence.
            lastBottom += M.lineGap
            y = lastBottom + M.lineGap
        }
        localTime.isHidden = localTime.stringValue.isEmpty
        clock.isHidden = localTime.isHidden
        if !localTime.isHidden {
            if apply {
                clock.frame = CGRect(x: inset, y: y + (M.line - M.glyphSide) / 2, width: M.glyphSide, height: M.glyphSide)
                let x = inset + M.glyphSide + M.clockTextGap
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
        y += M.sectionPadding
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
        y += M.sectionPadding
        if apply {
            contactCaption.frame = lineFrame(contactCaption, x: inset, y: y, line: M.captionLine, width: textWidth)
        }
        y += M.captionLine + M.captionGap
        if apply {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            contactTile.frame = CGRect(origin: CGPoint(x: inset, y: y + 0.75), size: M.tileSize)
            CATransaction.commit()
            contactGlyph.frame = CGRect(
                x: inset + M.tileGlyphOrigin.x, y: y + 0.75 + M.tileGlyphOrigin.y, width: M.glyphSide, height: M.glyphSide)
            let x = inset + M.contactText
            contactLabel.frame = lineFrame(contactLabel, x: x, y: y, line: M.contactLabelLine, width: inset + textWidth - x)
            userID.frame = lineFrame(userID, x: x, y: y + M.contactValueTop, line: M.line, width: inset + textWidth - x)
        }
        y += M.contactRow
        for section in sections {
            y += M.sectionPadding
            rule()
            y += M.sectionPadding
            // The rows' own inset puts their words on the pane's.
            let x = inset - DetailsRowMetrics.rowInset - M.fieldInset
            let height = section.height(forWidth: width - 2 * x)
            if apply {
                section.frame = CGRect(x: x, y: y, width: width - 2 * x, height: height)
            }
            y += height
        }
        return y + (sections.isEmpty ? M.lastSectionPadding : M.sectionPadding / 2)
    }
}
