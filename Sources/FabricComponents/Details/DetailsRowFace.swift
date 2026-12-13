public import AppKit

/// The measured content rows in a details card or profile section (DESIGN §3.13.2 and §3.13.3).
nonisolated package enum DetailsRowMetrics {
    /// The default column before the parent supplies a width.
    package static let initialWidth: CGFloat = 512
    /// Horizontal inset in a bordered card.
    package static let rowInset: CGFloat = 21
    /// Minimum label and value content height before the card rule.
    package static let labelRowMinimum: CGFloat = 77
    /// Above and below wrapped labels or a value.
    package static let labelRowPadding: CGFloat = 16
    /// A single row text line.
    package static let rowLine: CGFloat = 22.5
    /// A single-line disclosure or action.
    package static let row: CGFloat = 54
    /// A disclosure with a subtitle.
    package static let subtitleRowOne: CGFloat = 72
    /// The large Name row portrait.
    package static let identityAvatar: CGFloat = 48
    /// Space between the Name row's portrait and its label.
    package static let identityImageGap: CGFloat = 12
    /// The height of a shared conversation or paging link.
    package static let conversationRow: CGFloat = 32
    /// The compact conversation picture.
    package static let conversationAvatar: CGFloat = 20
    /// Space after the compact picture.
    package static let conversationImageGap: CGFloat = 10
    /// The slot for a row's action symbol.
    package static let symbolText: CGFloat = 33
    /// The 17 pt action symbol in the leading slot.
    package static let actionSymbol: CGFloat = 17
    /// The leading symbol's optical centre.
    package static let symbolCentre: CGFloat = 10.5
    /// After the last line in a checkbox row.
    package static let checkboxFoot: CGFloat = 20
    /// Slack's sentence beside a checkbox rides above its line slot by this much.
    package static let checkboxTextLift: CGFloat = 1
    /// From a heading to its select face.
    package static let selectGap: CGFloat = 16
    /// Between the title and subtitle.
    package static let subtitleGap: CGFloat = 2
    /// Between leading text and a trailing control or value.
    package static let trailingGap: CGFloat = 12
    /// A value cannot take the title's full width.
    package static let minimumTitleWidth: CGFloat = 80
    /// At least this much width is used to measure a wrapped line.
    package static let minimumTextWidth: CGFloat = 40
    /// The trailing link baseline sits one point below the label.
    package static let linkBaselineDrop: CGFloat = 1
    /// The native focus ring is inset inside the card.
    package static let focusInset: CGFloat = 3
    /// The focus shape follows the rounded row.
    package static let focusRadius: CGFloat = 6
}

/// A row that measures, places and paints the supplied native controls.
open class DetailsRowFace: NSView {
    /// The supported row layouts.
    nonisolated package enum Kind: CaseIterable, Sendable, Equatable {
        /// Label over a value, sometimes with a picture or trailing link.
        case label
        /// Label and a checkbox beside a wrapped explanation.
        case toggle
        /// Label and a selection control.
        case select
        /// A static value, action or disclosure, with an optional subtitle.
        case value
        /// A wrapped note.
        case note
        /// A room tile and its title.
        case conversation
        /// A shared conversation at C34's compact pitch.
        case sharedConversation
        /// One standalone link.
        case link
        /// One standalone button.
        case button
    }

    /// The selected row layout.
    private let kind: Kind
    /// The measured title.
    package let title: NSTextField
    /// The label row value or trailing detail.
    package let detail: NSTextField?
    /// A value row’s subtitle.
    package let subtitle: NSTextField?
    /// A title's leading symbol.
    package let symbol: NSImageView?
    /// A title's leading picture.
    private let avatar: NSView?
    /// The static C38 shapes for a compact conversation still waiting for a name.
    private let placeholder: NSView?
    /// The link measured beside a title or in its own row.
    private let faceLink: NSButton?
    /// The sole action on a button row.
    private let faceButton: NSButton?
    /// The checkbox beside its sentence.
    private let faceCheckbox: NSView?
    /// The select whose available width is capped by its role.
    private let faceSelect: NSView?
    /// Keeps the select within its usual width.
    private let maximumSelectWidth: CGFloat
    /// The offset from the text baseline to a checkbox's optical center.
    private let checkboxCapCentre: CGFloat
    /// The link's ascent when aligning it to a label's baseline.
    private let titleLinkAscender: CGFloat
    /// The card and profile reserve the same inset for their controls.
    private let inset = DetailsRowMetrics.rowInset

    /// Installs the native parts in their control and accessibility order.
    package init(
        kind: Kind, title: NSTextField, detail: NSTextField?, subtitle: NSTextField?, symbol: NSImageView?, avatar: NSView?,
        link: NSButton?, button: NSButton?, checkbox: NSView?, select: NSView?, maximumSelectWidth: CGFloat,
        checkboxCapCentre: CGFloat, titleLinkAscender: CGFloat, placeholder: NSView? = nil
    ) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.subtitle = subtitle
        self.symbol = symbol
        self.avatar = avatar
        self.placeholder = placeholder
        faceLink = link
        faceButton = button
        faceCheckbox = checkbox
        faceSelect = select
        self.maximumSelectWidth = maximumSelectWidth
        self.checkboxCapCentre = checkboxCapCentre
        self.titleLinkAscender = titleLinkAscender
        super.init(frame: CGRect(x: 0, y: 0, width: DetailsRowMetrics.initialWidth, height: DetailsRowMetrics.row))
        for view in [avatar, symbol, title, detail, subtitle, link, button, checkbox, select, placeholder] as [NSView?] {
            if let view {
                addSubview(view)
            }
        }
    }

    /// Details rows are assembled in code.
    public required init?(coder: NSCoder) { nil }

    /// Details rows read downward.
    override public var isFlipped: Bool { true }

    /// The row's height at `width` (3.13.2), as Slack's rows: a label row is its label's 22 pt line over its value's
    /// lines with 16 pt above and below, at least 76 pt and at least its avatar with the same padding, and in a card the
    /// 1 pt line under it; a checkbox row
    /// the same with 20 pt below its sentence; a select row its label's line, 16 pt, the 36 pt box and 16 pt; a subtitle
    /// row is 72 pt; every other row 54 pt.
    package func height(forWidth width: CGFloat) -> CGFloat {
        switch kind {
        case .label:
            let valueHeight = detail?.sizeThatFits(CGSize(width: statementWidth(in: width), height: .greatestFiniteMagnitude)).height ?? 0
            let text = DetailsRowMetrics.labelRowPadding * 2 + DetailsRowMetrics.rowLine + valueHeight
            let avatarHeight = avatar == nil ? 0 : DetailsRowMetrics.identityAvatar + 2 * DetailsRowMetrics.labelRowPadding
            return max(DetailsRowMetrics.labelRowMinimum, (text * 2).rounded(.up) / 2, avatarHeight) + DetailsSectionMetrics.rule
        case .toggle:
            let lineHeight = detail?.sizeThatFits(CGSize(width: checkboxTextWidth(in: width), height: .greatestFiniteMagnitude)).height ?? 0
            return (DetailsRowMetrics.labelRowPadding + DetailsRowMetrics.rowLine + lineHeight + DetailsRowMetrics.checkboxFoot).rounded(.up)
        case .select:
            return DetailsRowMetrics.labelRowPadding * 2 + DetailsRowMetrics.rowLine + DetailsRowMetrics.selectGap + SelectMetrics.height
        case .value where subtitle != nil:
            return DetailsRowMetrics.subtitleRowOne
        case .value where wrapsStatement:
            let textHeight = title.sizeThatFits(CGSize(width: statementWidth(in: width), height: .greatestFiniteMagnitude)).height
            if textHeight <= DetailsRowMetrics.rowLine.rounded(.up) { return DetailsRowMetrics.row }
            return max(DetailsRowMetrics.row, (textHeight + 2 * DetailsRowMetrics.labelRowPadding).rounded(.up))
        case .note:
            let textHeight = title.sizeThatFits(CGSize(width: max(width - 2 * inset, DetailsRowMetrics.minimumTextWidth), height: .greatestFiniteMagnitude)).height
            return (textHeight + 2 * DetailsRowMetrics.labelRowPadding).rounded(.up)
        case .conversation, .link:
            return DetailsRowMetrics.conversationRow
        case .sharedConversation:
            return CompactListRowVariant.sharedConversation.height
        case .value, .button:
            return DetailsRowMetrics.row
        }
    }

    /// Whether this is a static statement that wraps (a value row with no value, no subtitle and a title of more than one
    /// line, N28F-11): it grows by its lines instead of cutting its last words at the panel's 320 pt.
    private var wrapsStatement: Bool {
        kind == .value && subtitle == nil && (detail == nil || detail?.isHidden == true) && title.maximumNumberOfLines != 1
    }

    /// A wrapping statement's width: the row less its insets and its symbol.
    private func statementWidth(in width: CGFloat) -> CGFloat {
        max(width - textLeading - inset, DetailsRowMetrics.minimumTextWidth)
    }

    /// A checkbox row's sentence width.
    private func checkboxTextWidth(in width: CGFloat) -> CGFloat {
        max(width - 2 * inset - DetailsChoiceMetrics.sentenceIndent, DetailsRowMetrics.minimumTextWidth)
    }

    /// The text column's leading edge: after the avatar or symbol where there is one.
    private var textLeading: CGFloat {
        if kind == .conversation {
            return inset + DetailsRowMetrics.conversationAvatar + DetailsRowMetrics.conversationImageGap
        }
        if avatar != nil {
            return inset + DetailsRowMetrics.identityAvatar + DetailsRowMetrics.identityImageGap
        }
        if symbol != nil {
            return inset + DetailsRowMetrics.symbolText
        }
        return inset
    }

    /// A label row's title width: the row less its insets, its avatar and its link.
    private func labelTextWidth(in width: CGFloat) -> CGFloat {
        let linkWidth = faceLink.map { $0.attributedTitle.size().width.rounded(.up) + DetailsRowMetrics.trailingGap } ?? 0
        return max(width - textLeading - inset - linkWidth, DetailsRowMetrics.minimumTextWidth)
    }

    /// Places the row's parts in its form.
    override open func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        let leading = textLeading
        let trailing = width - inset
        switch kind {
        case .label:
            let textWidth = labelTextWidth(in: width)
            let line = DetailsRowMetrics.rowLine
            let labelHeight = title.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
            title.frame = CGRect(x: leading, y: (DetailsRowMetrics.labelRowPadding + (line - labelHeight) / 2).rounded(), width: textWidth, height: labelHeight)
            if let detail {
                // Slack's value runs under the link, across the whole column.
                let valueWidth = statementWidth(in: width)
                let valueHeight = detail.sizeThatFits(CGSize(width: valueWidth, height: .greatestFiniteMagnitude)).height
                let top = DetailsRowMetrics.labelRowPadding + line
                detail.frame = CGRect(x: leading, y: top, width: valueWidth, height: valueHeight)
            }
            if let avatar {
                avatar.frame = CGRect(x: inset, y: DetailsRowMetrics.labelRowPadding, width: DetailsRowMetrics.identityAvatar, height: DetailsRowMetrics.identityAvatar)
            }
            if let link = faceLink {
                // Slack sets "Edit" on a baseline 1 pt under the label's (`channel-header/039`: its ink 2 pt lower than
                // a link centred on the label).
                let size = link.attributedTitle.size()
                let linkHeight = size.height.rounded(.up)
                let baseline = title.frame.minY + (title.font?.ascender ?? 0) + DetailsRowMetrics.linkBaselineDrop
                let linkAscender = titleLinkAscender
                link.frame = CGRect(
                    x: trailing - size.width.rounded(.up), y: (baseline - linkAscender).rounded(), width: size.width.rounded(.up), height: linkHeight)
            }
        case .link:
            if let link = faceLink {
                let size = link.intrinsicContentSize
                link.frame = CGRect(x: inset, y: ((height - size.height) / 2).rounded(), width: min(size.width, max(width - 2 * inset, 0)), height: size.height)
            }
        case .button:
            if let button = faceButton {
                let size = button.intrinsicContentSize
                button.frame = CGRect(x: inset, y: ((height - size.height) / 2).rounded(), width: size.width, height: size.height)
            }
        case .toggle:
            let line = DetailsRowMetrics.rowLine
            let titleHeight = title.sizeThatFits(CGSize(width: width - 2 * inset, height: .greatestFiniteMagnitude)).height
            title.frame = CGRect(x: inset, y: (DetailsRowMetrics.labelRowPadding + (line - titleHeight) / 2).rounded(), width: width - 2 * inset, height: titleHeight)
            let textWidth = checkboxTextWidth(in: width)
            let top = DetailsRowMetrics.labelRowPadding + line - DetailsRowMetrics.checkboxTextLift
            if let detail {
                /// The square starts at the heading's leading edge.
                let boxLeading = title.frame.minX
                let lineHeight = detail.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
                detail.frame = CGRect(x: boxLeading + DetailsChoiceMetrics.sentenceIndent, y: top, width: textWidth, height: lineHeight)
                /// The first baseline in the row's top-down coordinates.
                let baseline = detail.alignmentRect(forFrame: detail.frame).minY + detail.firstBaselineOffsetFromTop
                /// The size of the square the checkbox draws.
                let side = ChoiceMarkVariant.details.side
                /// The centre of the raised capital letters in the sentence's first line.
                let centre = baseline - checkboxCapCentre
                faceCheckbox?.frame = CGRect(
                    x: boxLeading, y: centre - side / 2, width: side, height: side)
            }
        case .select:
            let line = DetailsRowMetrics.rowLine
            title.sizeToFit()
            title.frame = CGRect(
                x: inset, y: (DetailsRowMetrics.labelRowPadding + (line - title.frame.height) / 2).rounded(), width: min(title.frame.width, width - 2 * inset),
                height: title.frame.height)
            if let select = faceSelect {
                let boxWidth = min(maximumSelectWidth, width - 2 * inset)
                select.frame = CGRect(x: inset, y: DetailsRowMetrics.labelRowPadding + line + DetailsRowMetrics.selectGap, width: boxWidth, height: SelectMetrics.height)
            }
        case .note:
            let textWidth = max(width - 2 * inset, DetailsRowMetrics.minimumTextWidth)
            let textHeight = title.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
            title.frame = CGRect(x: inset, y: DetailsRowMetrics.labelRowPadding, width: textWidth, height: textHeight)
        case .conversation:
            let side = DetailsRowMetrics.conversationAvatar
            avatar?.frame = CGRect(x: inset, y: ((height - side) / 2).rounded(), width: side, height: side)
            title.sizeToFit()
            title.frame = CGRect(x: leading, y: ((height - title.frame.height) / 2).rounded(), width: max(trailing - leading, 0), height: title.frame.height)
        case .sharedConversation:
            let frames = CompactListRowVariant.sharedConversation.frames(
                in: bounds, role: .entry, hasLeading: avatar != nil, titleWidth: title.intrinsicContentSize.width, detailWidth: nil,
                rtl: userInterfaceLayoutDirection == .rightToLeft)
            avatar?.frame = frames.leading
            title.frame = frames.title
            placeholder?.frame = bounds
        default:
            var right = trailing
            if let detail, !detail.isHidden {
                detail.sizeToFit()
                let detailWidth = min(detail.frame.width, max(right - leading - DetailsRowMetrics.minimumTitleWidth, DetailsRowMetrics.minimumTextWidth))
                detail.frame = CGRect(x: right - detailWidth, y: ((height - detail.frame.height) / 2).rounded(), width: detailWidth, height: detail.frame.height)
                right = detail.frame.minX - DetailsRowMetrics.trailingGap
            }
            if let symbol, let image = symbol.image {
                let size = (symbol as? DetailsDisclosureMark)?.intrinsicContentSize ?? image.size
                symbol.frame = CGRect(
                    x: (inset + DetailsRowMetrics.symbolCentre - size.width / 2).rounded(), y: ((height - size.height) / 2).rounded(), width: size.width, height: size.height)
            }
            title.sizeToFit()
            let titleHeight = title.frame.height
            if let subtitle {
                subtitle.sizeToFit()
                let pair = titleHeight + DetailsRowMetrics.subtitleGap + subtitle.frame.height
                let top = ((height - pair) / 2).rounded()
                title.frame = CGRect(x: leading, y: top, width: max(right - leading, 0), height: titleHeight)
                subtitle.frame = CGRect(x: leading, y: title.frame.maxY + DetailsRowMetrics.subtitleGap, width: max(right - leading, 0), height: subtitle.frame.height)
                subtitle.toolTip = subtitle.stringValue
            } else if wrapsStatement {
                let textHeight = title.sizeThatFits(CGSize(width: statementWidth(in: width), height: .greatestFiniteMagnitude)).height.rounded(.up)
                title.frame = CGRect(x: leading, y: ((height - textHeight) / 2).rounded(), width: statementWidth(in: width), height: textHeight)
            } else {
                title.frame = CGRect(x: leading, y: ((height - titleHeight) / 2).rounded(), width: max(right - leading, 0), height: titleHeight)
            }
        }
        alignLeadingText()
    }

    /// Puts each leading label's words, not its cell, on the column edge, as Auto Layout places Slack-matched labels.
    private func alignLeadingText() {
        if kind == .conversation || kind == .sharedConversation { return }
        var fields = [title, subtitle]
        if kind == .label || kind == .toggle { fields.append(detail) }
        for case let field? in fields {
            field.frame.origin.x -= field.alignmentRectInsets.left
        }
    }

    /// Uses the shared hover plate without touching the row's fitted controls.
    package func showFill(_ colour: NSColor?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = colour?.cgColor
        CATransaction.commit()
    }

    /// The focus ring sits within the card edge.
    override public func drawFocusRingMask() {
        let radius = DetailsRowMetrics.focusRadius
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: radius, yRadius: radius).fill()
    }

    /// Inset just enough that the card’s bounds do not clip the ring.
    override public var focusRingMaskBounds: NSRect {
        /// Clearance from the card's edges on both axes.
        let inset = DetailsRowMetrics.focusInset
        return bounds.insetBy(dx: inset, dy: inset)
    }
}
