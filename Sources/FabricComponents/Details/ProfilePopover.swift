public import AppKit

/// The profile card, as Slack's member hover card (`p-member_profile_hover_card`) lays it out.
nonisolated package enum ProfilePopoverMetrics {
    package static let width: CGFloat = 340
    /// The frame around the portrait and under the actions.
    package static let padding: CGFloat = 16
    /// The role banner's height.
    package static let bannerHeight: CGFloat = 35.5
    /// The portrait's side, with the standard C28 radius.
    package static let photoSide: CGFloat = 72
    package static let previewSide: CGFloat = 40
    package static let previewInset: CGFloat = 12
    /// Space between the portrait and the text beside it.
    package static let photoToIdentity: CGFloat = 12
    /// The minimum measure retained for a name.
    package static let nameMeasure: CGFloat = 40
    /// Space between name and user ID.
    package static let nameGap: CGFloat = 0
    /// The identity block's height under the banner, down to the separator.
    package static let identityHeight: CGFloat = 109.5
    /// The name block's centre under the identity's top, where Slack centres it on the portrait's button.
    package static let identityCentre: CGFloat = 54.75
    /// The separator below the portrait.
    package static let separatorHeight: CGFloat = 1
    /// The first detail line's top under the separator's top.
    package static let firstLine: CGFloat = 17
    /// A detail line's height.
    package static let lineHeight: CGFloat = 22.5
    /// Space between detail lines.
    package static let lineGap: CGFloat = 4
    /// The action row's top after the last detail line.
    package static let actionTop: CGFloat = 12
    package static let actionInset: CGFloat = 18
    /// Gap between the two available actions.
    package static let actionGap = PillActionMetrics.gap
    package static let actionHeight = PillActionMetrics.compactHeight
    /// Where the detail's words start.
    package static let detailText: CGFloat = 44
    /// The decorative glyph's leading edge.
    package static let glyphX: CGFloat = 16
    /// The decorative glyph's size.
    package static let glyphSide: CGFloat = 20
}

/// A profile preview with a portrait, selectable identity, optional details and gated actions.
open class ProfilePopover: FlippedProgrammaticView {
    /// The fitted status or local time, next to its decorative symbol.
    package struct Detail {
        /// The selectable detail text.
        package let label: NSTextField
        /// The symbol or emoji placed beside it.
        package let glyph: NSView
        /// An emoji's native label may extend beyond the cross-axis glyph slot.
        package let fitGlyph: Bool

        /// A detail line whose native controls the popover arranges.
        package init(label: NSTextField, glyph: NSView, fitGlyph: Bool = false) {
            self.label = label
            self.glyph = glyph
            self.fitGlyph = fitGlyph
        }
    }

    /// A shorthand for this placement's measured dimensions.
    private typealias Metrics = ProfilePopoverMetrics
    /// The portrait tile, whose image is updated through the caller's picture binding.
    private let portrait: NSView
    /// The selectable name.
    private let nameLabel: NSTextField
    /// The selectable user ID.
    private let userLabel: NSTextField
    /// The role banner's words, if the person has a role here.
    private let bannerLabel: NSTextField?
    /// The optional detail rows in reading order.
    private let details: [Detail]
    /// The actions, already checked against account capability.
    private let actions: [NSButton]
    /// A simple hover preview places the identity between the portrait and the action.
    private let inline: Bool
    /// The banner's fill.
    private let banner = CALayer()
    /// The line separating the details and actions from the identity.
    private let separator = CALayer()

    /// Installs the picture, text and available native controls as one accessibility group.
    package init(portrait: NSView, name: NSTextField, user: NSTextField, banner: NSTextField? = nil, details: [Detail], actions: [NSButton], inline: Bool = false) {
        self.portrait = portrait
        self.nameLabel = name
        self.userLabel = user
        self.bannerLabel = banner
        self.details = details
        self.actions = actions
        self.inline = inline
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(self.banner)
        layer?.addSublayer(separator)
        [portrait, name, user].forEach(addSubview)
        if let banner { addSubview(banner) }
        for detail in details {
            detail.glyph.setAccessibilityElement(false)
            (detail.glyph as? NSControl)?.cell?.setAccessibilityElement(false)
            addSubview(detail.glyph)
            addSubview(detail.label)
        }
        actions.forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// The identity's top, under the banner when there is one.
    private var identityTop: CGFloat { bannerLabel == nil ? 0 : Metrics.bannerHeight }

    /// The line spans the card at this distance from the top.
    private var separatorY: CGFloat { identityTop + Metrics.identityHeight }

    /// The top of detail line `index`.
    private func lineTop(at index: Int) -> CGFloat {
        separatorY + Metrics.firstLine + CGFloat(index) * (Metrics.lineHeight + Metrics.lineGap)
    }

    /// The action row starts under the last detail line, or under the separator without one.
    private var actionsY: CGFloat {
        details.isEmpty ? separatorY + Metrics.separatorHeight + Metrics.actionTop : lineTop(at: details.count - 1) + Metrics.lineHeight + Metrics.actionTop
    }

    /// The popover fits its available details and actions.
    package var height: CGFloat {
        if inline { return (identityTop + Metrics.previewSide + 2 * Metrics.previewInset).rounded(.up) }
        return (actionsY + (actions.isEmpty ? 0 : Metrics.actionHeight) + Metrics.padding).rounded(.up)
    }

    /// Keep Message close to the name without squeezing a longer address.
    package var cardWidth: CGFloat {
        guard inline else { return Metrics.width }
        let identity = max(nameLabel.intrinsicContentSize.width, userLabel.intrinsicContentSize.width)
        let action = actions.first.map { $0.intrinsicContentSize.width + Metrics.photoToIdentity } ?? 0
        let width = 2 * Metrics.previewInset + Metrics.previewSide + Metrics.photoToIdentity + identity + action
        return min(Metrics.width, max(260, ceil(width)))
    }

    /// Fits the visible controls with their native typography.
    package func layoutPopover(background: NSColor, divider: NSColor, bannerFill: NSColor? = nil) {
        let width = bounds.width
        if let bannerLabel {
            bannerLabel.sizeToFit()
            let height = bannerLabel.frame.height
            bannerLabel.frame = CGRect(x: Metrics.padding - ProfileDocumentMetrics.fieldInset, y: (Metrics.bannerHeight - height) / 2,
                                       width: min(bannerLabel.frame.width, width - 2 * Metrics.padding), height: height)
        }
        let side = inline ? Metrics.previewSide : Metrics.photoSide
        let inset = inline ? Metrics.previewInset : Metrics.padding
        portrait.frame = CGRect(x: inset, y: identityTop + inset, width: side, height: side)
        let x = portrait.frame.maxX + Metrics.photoToIdentity - ProfileDocumentMetrics.fieldInset
        var end = width - inset
        if inline, let action = actions.first {
            let measure = min(ceil(action.intrinsicContentSize.width), max(0, end - x - Metrics.nameMeasure - Metrics.actionGap))
            action.frame = CGRect(x: end - measure, y: portrait.frame.midY - Metrics.actionHeight / 2,
                                  width: measure, height: Metrics.actionHeight)
            end = action.frame.minX - Metrics.actionGap
        }
        let available = max(end - x, Metrics.nameMeasure)
        nameLabel.sizeToFit()
        userLabel.sizeToFit()
        let showsUser = !userLabel.stringValue.isEmpty
        let block = nameLabel.frame.height + (showsUser ? Metrics.nameGap + userLabel.frame.height : 0)
        let top = (inline ? portrait.frame.midY : identityTop + Metrics.identityCentre) - block / 2
        nameLabel.frame = CGRect(x: x, y: top, width: min(nameLabel.frame.width, available), height: nameLabel.frame.height)
        userLabel.isHidden = !showsUser
        userLabel.frame = CGRect(x: x, y: nameLabel.frame.maxY + Metrics.nameGap,
                                 width: min(userLabel.frame.width, available), height: userLabel.frame.height)
        placeDetails(width: width)
        if !inline { placeActions(width: width) }
        HorizontalLayoutMirror(self).apply(to: subviews)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = background.cgColor
        banner.isHidden = bannerLabel == nil
        banner.frame = CGRect(x: 0, y: 0, width: width, height: Metrics.bannerHeight)
        banner.backgroundColor = bannerFill?.cgColor
        separator.isHidden = inline
        separator.frame = CGRect(x: 0, y: separatorY, width: width, height: Metrics.separatorHeight)
        separator.backgroundColor = divider.cgColor
        CATransaction.commit()
    }

    /// Each available detail takes one line, its glyph before its words.
    private func placeDetails(width: CGFloat) {
        for (index, detail) in details.enumerated() {
            let top = lineTop(at: index)
            let label = detail.label
            label.sizeToFit()
            label.frame = CGRect(x: Metrics.detailText - ProfileDocumentMetrics.fieldInset, y: top + (Metrics.lineHeight - label.frame.height) / 2,
                                 width: min(label.frame.width, max(width - Metrics.padding - Metrics.detailText, 0)), height: label.frame.height)
            let side = Metrics.glyphSide
            let slot = CGRect(x: Metrics.glyphX, y: top + (Metrics.lineHeight - side) / 2, width: side, height: side)
            if detail.fitGlyph {
                let size = detail.glyph.fittingSize
                detail.glyph.frame = CGRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2, width: size.width, height: size.height)
            } else {
                detail.glyph.frame = slot
            }
        }
    }

    /// Two actions share the row as equal halves; a single action takes the row.
    private func placeActions(width: CGFloat) {
        guard !actions.isEmpty else {
            return
        }
        let available = max(width - 2 * Metrics.actionInset - CGFloat(actions.count - 1) * Metrics.actionGap, 0)
        let side = (available / CGFloat(actions.count)).rounded(.down)
        for (index, action) in actions.enumerated() {
            action.frame = CGRect(x: Metrics.actionInset + CGFloat(index) * (side + Metrics.actionGap), y: actionsY,
                                  width: side, height: Metrics.actionHeight)
        }
    }
}
