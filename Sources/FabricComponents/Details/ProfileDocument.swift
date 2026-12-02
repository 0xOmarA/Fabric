public import AppKit

/// The profile's shared scroll body in DESIGN §3.13.3.
nonisolated package enum ProfileDocumentMetrics {
    /// The side inset shared by the profile panel's portrait, identity and controls.
    package static let paneInset = PersonPictureTokens.profileInset
    /// Space above the profile picture.
    package static let photoTop = PersonPictureTokens.profileTop
    /// Space from the picture to the person’s name.
    package static let nameGap: CGFloat = 16
    /// Space between the identity lines and commands.
    package static let actionGap: CGFloat = 16
    /// Space from identity or commands to the first detail section.
    package static let sectionsGap: CGFloat = 20
    /// Between the bordered cards beneath a profile's actions.
    package static let cardGap: CGFloat = 12
    /// Always allow two full-width button shares after the overflow slot.
    package static let actionShares = 2
    /// Initial document proposal before it is placed in a clip view.
    package static let initialSize = CGSize(width: 400, height: 800)
    /// A profile shown in less than this height (a 480 pt window) keeps its portrait small, so the name, presence and
    /// the actions show without scrolling, as Slack's narrow profile keeps them (A137).
    package static let shortPane: CGFloat = 560
    /// The portrait's side in a short pane.
    package static let shortPanePortrait: CGFloat = 120

    /// The portrait's side for `width` of content shown `visibleHeight` tall: the width's portrait, at most
    /// `shortPanePortrait` in a short pane.
    package static func portraitSide(width: CGFloat, visibleHeight: CGFloat?) -> CGFloat {
        let side = PersonPictureSize.profile(availableWidth: width).side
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
    /// The name and optional verification seal.
    package let name: NSTextField
    /// A separate trailing slot keeps the verification seal visible when the name truncates.
    package let nameMark = NSImageView()
    /// The selectable user ID.
    package let userID: NSTextField
    /// The presence text beside the mark.
    package let presence: NSTextField
    /// The optional status.
    package let status: NSTextField
    /// The time label and the clock to its left.
    package let localTime: NSTextField
    /// The current read failure, where one was reported.
    package let serverStatus: NSTextField
    /// The clock is decorative; the time label is the accessible element.
    package let clock = DetailsGlyphs.clockView(side: ProfileIdentityLines.clockSide)
    /// The presence disc or ring, sharing the identity column with the clock.
    private let presenceMark = CAShapeLayer()
    /// The current visible mark.
    private var presenceLook = PresenceLook.none
    /// The controls allowed by this profile.
    package var actionSlots: [ActionSlot] = []
    /// The visible detail sections.
    package var sections: [DetailsSection] = []
    /// A generated identity tile shares its row with the name.
    package var compactPortrait = false

    /// Installs the person picture and native identity labels once.
    package init(
        inset: CGFloat, photo: PersonPictureView, name: NSTextField, userID: NSTextField, presence: NSTextField,
        status: NSTextField, localTime: NSTextField, serverStatus: NSTextField
    ) {
        self.inset = inset
        self.photo = photo
        self.name = name
        self.userID = userID
        self.presence = presence
        self.status = status
        self.localTime = localTime
        self.serverStatus = serverStatus
        super.init(frame: CGRect(origin: .zero, size: ProfileDocumentMetrics.initialSize))
        nameMark.setAccessibilityElement(false)
        addSubview(nameMark)
        wantsLayer = true
        for view in [photo, name, userID, presence, status, clock, localTime, serverStatus] as [NSView] {
            addSubview(view)
        }
        layer?.addSublayer(presenceMark)
    }

    /// Profile documents are installed in code.
    public required init?(coder: NSCoder) { nil }

    /// The page flows downward from the shared slot.
    override public var isFlipped: Bool { true }

    /// Updates the marker style before fitting the marked line.
    package func showPresence(_ look: PresenceLook, online: NSColor, away: NSColor) {
        presenceLook = look
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        presenceMark.fillColor = look == .online ? online.cgColor : nil
        presenceMark.strokeColor = look == .away ? away.cgColor : nil
        presenceMark.lineWidth = ProfileIdentityLines.awayStroke
        CATransaction.commit()
    }

    /// Places every part at `width` when `apply`, and returns the height they take.
    package func layoutProfile(width: CGFloat, apply: Bool) -> CGFloat {
        let textWidth = max(width - 2 * inset, 0)
        let side = compactPortrait ? 48 : ProfileDocumentMetrics.portraitSide(width: width, visibleHeight: enclosingScrollView?.contentView.bounds.height)
        let pictureSize = compactPortrait ? PersonPictureSize.avatar(side) : .profile(availableWidth: side + PersonPictureTokens.profileMargin)
        let titleInset = compactPortrait ? side + ProfileDocumentMetrics.nameGap : 0
        var y = ProfileDocumentMetrics.photoTop
        if apply {
            photo.pictureSize = pictureSize
            photo.frame = CGRect(x: inset, y: y, width: side, height: side)
        }
        if !compactPortrait { y += side + ProfileDocumentMetrics.nameGap }
        let titleWidth = max(1, textWidth - titleInset)
        let markWidth = nameMark.image == nil ? 0 : nameMark.intrinsicContentSize.width + 4
        let textRoom = max(0, titleWidth - markWidth)
        let nameHeight = name.sizeThatFits(CGSize(width: textRoom, height: .greatestFiniteMagnitude)).height
        if apply {
            let titleY = compactPortrait ? y + max(0, (side - nameHeight) / 2) : y
            let rtl = userInterfaceLayoutDirection == .rightToLeft
            let start = inset + titleInset
            name.frame = CGRect(x: start + (rtl ? markWidth : 0), y: titleY, width: textRoom, height: nameHeight)
            if markWidth > 0 {
                let used = min(textRoom, ceil(name.attributedStringValue.size().width))
                let size = nameMark.intrinsicContentSize
                let line = name.font?.boundingRectForFont.height ?? size.height
                let x = rtl ? start + titleWidth - used - markWidth : start + used + 4
                nameMark.frame = CGRect(x: x, y: titleY + max(0, (line - size.height) / 2), width: size.width, height: size.height)
            }
        }
        y += compactPortrait ? max(side, nameHeight) + ProfileDocumentMetrics.nameGap / 2 : nameHeight
        /// Places the visible label after its predecessor and returns its optional mark's frame.
        func place(_ label: NSTextField, glyphSide: CGFloat = 0, wraps: Bool = false) -> CGRect {
            let textHeight = wraps
                ? label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
                : label.fittingSize.height
            let line = ProfileIdentityLines.line(after: y, inset: inset, width: textWidth, textHeight: textHeight, glyphSide: glyphSide)
            if apply {
                label.frame = line.text
            }
            y = line.bottom
            return line.glyph
        }
        _ = place(userID)
        presence.isHidden = presence.stringValue.isEmpty
        presenceMark.isHidden = presence.isHidden || presenceLook == .none
        if !presence.isHidden {
            let pathInset = ProfileIdentityLines.presencePathInset
            let side = presenceMark.isHidden ? 0 : ProfileIdentityLines.presenceSide + 2 * pathInset
            let glyph = place(presence, glyphSide: side)
            if apply, !presenceMark.isHidden {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                presenceMark.frame = glyph
                let path = CGMutablePath()
                path.addEllipse(in: CGRect(origin: .zero, size: glyph.size).insetBy(dx: pathInset, dy: pathInset))
                presenceMark.path = path
                CATransaction.commit()
            }
        }
        status.isHidden = status.stringValue.isEmpty
        if !status.isHidden {
            _ = place(status, wraps: true)
        }
        localTime.isHidden = localTime.stringValue.isEmpty
        clock.isHidden = localTime.isHidden
        if !localTime.isHidden {
            let glyph = place(localTime, glyphSide: ProfileIdentityLines.clockSide)
            if apply {
                clock.frame = glyph
            }
        }
        if !serverStatus.isHidden {
            _ = place(serverStatus, wraps: true)
        }
        if !actionSlots.isEmpty {
            y += ProfileDocumentMetrics.actionGap
            let stretching = actionSlots.count { !$0.overflow }
            let shares = max(stretching, ProfileDocumentMetrics.actionShares)
            let fixed = ProfileSplitActionMetrics.height + PillActionMetrics.gap
            let shared = max(((textWidth - fixed - CGFloat(shares - 1) * PillActionMetrics.gap) / CGFloat(shares)).rounded(.down), 0)
            var x = inset
            for slot in actionSlots {
                let width = slot.overflow ? ProfileSplitActionMetrics.height : shared
                if apply {
                    slot.view.frame = CGRect(x: x, y: y, width: width, height: ProfileSplitActionMetrics.height)
                }
                x += width + PillActionMetrics.gap
            }
            y += ProfileSplitActionMetrics.height
        }
        y += sections.isEmpty ? 0 : ProfileDocumentMetrics.sectionsGap
        for (index, section) in sections.enumerated() {
            if index > 0 { y += ProfileDocumentMetrics.cardGap }
            let height = section.height(forWidth: textWidth)
            if apply {
                section.frame = CGRect(x: inset, y: y, width: textWidth, height: height)
            }
            y += height
        }
        return y + DetailsCardDocumentMetrics.foot
    }

}
