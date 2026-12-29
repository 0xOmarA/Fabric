package import AppKit

/// Measured anatomy shared by the compact people popovers and the editor's linear suggestions.
nonisolated package enum CompactListRowVariant: Sendable, Equatable {
    /// C66's 28 pt poll detail row, with detail against the trailing inset.
    case poll
    /// C66's reactions row with room for the scroller and a fixed-width time or count.
    case reaction(scroller: CGFloat)
    /// Seen By's receipt with a larger portrait and a protected timestamp column.
    case receipt(scroller: CGFloat)
    /// The recipient field's 32 pt result, with the address just after the name.
    case recipient
    /// The composer completion's 32 pt row, with the match in the title.
    case completion
    /// The composer's two-line command row, Slack's: the command over what it does, its app's picture at the top.
    case command
    /// The 28 pt shared conversation on a profile's pushed page.
    case sharedConversation

    /// The measured row pitch, including the leading picture's vertical clearance.
    package var height: CGFloat {
        switch self {
        case .poll, .reaction, .sharedConversation: 28
        case .receipt: 40
        case .recipient, .completion: 32
        case .command: 60
        }
    }

    /// The recipient name's measured font size.
    package static let recipientTitleSize: CGFloat = 14

    /// The recipient row's leading and trailing inset.
    package static let recipientInset: CGFloat = 8
    /// The gap between a recipient's name and address.
    package static let recipientGap: CGFloat = 6

    /// The shared picture size across these compact people and suggestion rows.
    package static let pictureSide: CGFloat = 20
    /// The completion row's leading and trailing gutters.
    package static let completionInset: CGFloat = 16
    /// The gap after a picture and after the completion title.
    package static let completionGap: CGFloat = 8
    /// The native label cell's space outside the measured title ink.
    private static let completionLabelClearance: CGFloat = 4
    /// A command row's picture below the row's top.
    private static let commandPictureTop: CGFloat = 14
    /// A command row's first line below the row's top.
    private static let commandTitleTop: CGFloat = 12
    /// A command row's second line below the row's top.
    private static let commandDetailTop: CGFloat = 33.5
    /// The emoji glyph can extend beyond the standard picture slot.
    private static let completionGlyphOverhang = CGSize(width: 4, height: 3)

    /// The measured leading slot in this placement.
    package var leadingSide: CGFloat {
        if case .receipt = self { 28 } else { Self.pictureSide }
    }

    /// Horizontal distances from the leading and trailing edges.
    private var insets: (left: CGFloat, right: CGFloat) {
        switch self {
        case .poll: (12, 12)
        case .reaction(let scroller): (14, 14 + scroller)
        case .receipt(let scroller): (4, 8 + scroller)
        case .recipient: (Self.recipientInset, Self.recipientInset)
        case .completion, .command: (Self.completionInset, Self.completionInset)
        case .sharedConversation: (DetailsRowMetrics.rowInset, DetailsRowMetrics.rowInset)
        }
    }

    /// A compact row can be a person's entry, a group heading, or a line that explains an empty group.
    package enum Role: Sendable, Equatable {
        /// A named entry, with an optional picture and detail.
        case entry
        /// A section heading and its count.
        case group
        /// One explanatory line.
        case notice
    }

    /// Frames are top-down. Row contents are leading-aligned in the current writing direction.
    package struct Frames: Equatable {
        /// The portrait or glyph slot.
        package let leading: CGRect
        /// The primary text.
        package let title: CGRect
        /// The trailing or inline detail.
        package let detail: CGRect
    }

    /// Measures the labels and their picture with one clearance calculation for each variant.
    package func frames(
        in bounds: CGRect, role: Role, hasLeading: Bool, titleWidth: CGFloat, detailWidth: CGFloat?, rtl: Bool, leadingWidth: CGFloat? = nil
    ) -> Frames {
        let left = bounds.minX + insets.left
        let right = bounds.maxX - insets.right
        let pictureSide = leadingSide
        let pictureGap: CGFloat = if case .receipt = self { 10 } else { Self.completionGap }
        let pictureY = self == .command ? bounds.minY + Self.commandPictureTop : bounds.midY - pictureSide / 2
        let picture = CGRect(x: left, y: pictureY, width: leadingWidth ?? pictureSide, height: pictureSide)
        let leading = hasLeading ? picture.maxX + pictureGap : left
        let available = max(right - leading, 0)
        if self == .command {
            let title = CGRect(x: leading, y: bounds.minY + Self.commandTitleTop, width: available, height: 20)
            let detail = CGRect(x: leading, y: bounds.minY + Self.commandDetailTop, width: available, height: 17)
            if rtl {
                let right = bounds.minX + bounds.maxX
                return Frames(leading: Self.mirror(picture, about: right), title: Self.mirror(title, about: right), detail: Self.mirror(detail, about: right))
            }
            return Frames(leading: picture, title: title, detail: detail)
        }
        let (title, detail) = textFrames(leading: leading, width: available, centre: bounds.midY, role: role,
                                         titleWidth: titleWidth, detailWidth: detailWidth)
        if rtl {
            let right = bounds.minX + bounds.maxX
            return Frames(leading: Self.mirror(picture, about: right), title: Self.mirror(title, about: right), detail: Self.mirror(detail, about: right))
        }
        return Frames(leading: picture, title: title, detail: detail)
    }

    /// Frames the two labels. In the trailing variants the title gives up space before the detail does.
    private func textFrames(
        leading: CGFloat, width: CGFloat, centre: CGFloat, role: Role, titleWidth: CGFloat, detailWidth: CGFloat?
    ) -> (title: CGRect, detail: CGRect) {
        let titleHeight: CGFloat
        let detailHeight: CGFloat
        let gap: CGFloat
        let titleMeasure: CGFloat
        let detailMeasure: CGFloat
        let detailX: CGFloat
        switch self {
        case .poll, .sharedConversation:
            titleHeight = 18
            detailHeight = 18
            gap = 8
            detailMeasure = min(detailWidth ?? 0, width)
            titleMeasure = detailWidth == nil ? width : max(width - gap - detailMeasure, 0)
            detailX = leading + width - detailMeasure
        case .reaction:
            titleHeight = role == .entry ? 18 : 17
            detailHeight = 17
            gap = 4
            let reserved: CGFloat = role == .group ? 44 : 106
            detailMeasure = detailWidth == nil ? 0 : min(reserved, width)
            titleMeasure = detailWidth == nil ? width : max(width - gap - detailMeasure, 0)
            detailX = leading + width - detailMeasure
        case .receipt:
            titleHeight = 20
            detailHeight = 17
            gap = 12
            detailMeasure = min(detailWidth ?? 0, width)
            titleMeasure = detailWidth == nil ? width : max(width - gap - detailMeasure, 0)
            detailX = leading + width - detailMeasure
        case .recipient, .completion, .command:
            titleHeight = 20
            detailHeight = 17
            gap = self == .recipient ? Self.recipientGap : Self.completionGap
            let inner = max(width - (detailWidth == nil ? 0 : gap), 0)
            let addressShare = min(detailWidth ?? 0, (inner / (self == .recipient ? 2 : 3)).rounded(.down))
            titleMeasure = min(titleWidth, inner - addressShare)
            detailX = leading + titleMeasure + gap
            detailMeasure = min(detailWidth ?? 0, inner - titleMeasure)
        }
        let titleY = self == .completion ? centre - titleHeight / 2 : (centre - titleHeight / 2).rounded(.up)
        let detailY = self == .completion ? centre - detailHeight / 2 : (centre - detailHeight / 2).rounded(.up)
        return (
            CGRect(x: leading, y: titleY, width: titleMeasure, height: titleHeight),
            CGRect(x: detailX, y: detailY, width: detailMeasure, height: detailHeight)
        )
    }

    /// Mirrors a leading-aligned frame without changing its measured width or text column.
    private static func mirror(_ rect: CGRect, about right: CGFloat) -> CGRect {
        CGRect(x: right - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

    /// Measures the native completion label, whose clearances differ from a recipient row.
    @MainActor fileprivate func titleWidth(for title: NSTextField) -> CGFloat {
        self == .completion ? title.attributedStringValue.size().width.rounded(.up) + Self.completionLabelClearance : title.intrinsicContentSize.width
    }

    /// Allows a native emoji font to extend beyond a 20 pt picture slot.
    @MainActor fileprivate func leadingFrame(_ slot: CGRect, for leading: NSView) -> CGRect {
        guard self == .completion, leading is NSTextField else { return slot }
        return slot.insetBy(dx: -Self.completionGlyphOverhang.width, dy: -Self.completionGlyphOverhang.height)
    }
}

/// The same passive body or linear option in the poll, reactions and suggestion lists.
package final class CompactListRowView: FlippedProgrammaticView {
    /// The named measured placement.
    private let variant: CompactListRowVariant
    /// Whether the row is an entry, a heading, or an empty-group line.
    private let role: CompactListRowVariant.Role
    /// The optional decorative picture or glyph, supplied by the caller.
    private let leading: NSView?
    /// The leading slot's width when narrower than the variant's picture; nil keeps the variant's.
    private let leadingWidth: CGFloat?
    /// The single-line text cell leaves two points on either side of its ink.
    private static let labelPadding: CGFloat = 4
    /// The main line. Existing match highlighting can supply attributed text.
    package let title = NSTextField(labelWithString: "")
    /// Time, count, account address or secondary information.
    package let detail = NSTextField(labelWithString: "")
    /// A second line with its own truncation, so a long title cannot displace an identity.
    private let subtitle: NSTextField?
    /// The active option's background, under its labels. Passive lists leave it clear.
    package var selection: NSColor? {
        didSet { needsDisplay = true }
    }
    /// A pointer held on this row leaves the keyboard's selection in place.
    package var pressedFill: NSColor? {
        didSet { needsDisplay = true }
    }

    /// A row with optional decoration. A passive row can expose one spoken name for all its contents.
    package init(
        variant: CompactListRowVariant, role: CompactListRowVariant.Role = .entry,
        leading: NSView? = nil, leadingWidth: CGFloat? = nil, spoken: String? = nil, subtitle: NSTextField? = nil
    ) {
        self.variant = variant
        self.role = role
        self.leading = leading
        self.leadingWidth = leadingWidth
        self.subtitle = subtitle
        super.init(frame: .zero)
        if let leading {
            leading.setAccessibilityElement(false)
            addSubview(leading)
        }
        for label in [title, detail, subtitle].compactMap({ $0 }) {
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        if let spoken {
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
            setAccessibilityLabel(spoken)
        } else {
            setAccessibilityElement(false)
        }
    }

    /// The table's own cell or the list's parent target can supply an activation.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Applies the keyboard option's whole-row bar, separate from AppKit's native selection.
    package override func draw(_ dirtyRect: NSRect) {
        if let selection {
            Self.drawSelection(in: bounds, colour: selection)
        }
        if let pressedFill {
            Self.drawSelection(in: bounds, colour: pressedFill)
        }
    }

    /// The same full-width keyboard highlight is used by the AppKit table adapter.
    package static func drawSelection(in bounds: CGRect, colour: NSColor) {
        colour.setFill()
        bounds.fill()
    }

    /// Measures the two labels with the current text's font, so the frames follow appearance updates and reuse.
    package override func layout() {
        super.layout()
        let recipient = variant == .recipient
        if recipient, let font = title.font, font.pointSize != CompactListRowVariant.recipientTitleSize {
            title.font = NSFont(descriptor: font.fontDescriptor, size: CompactListRowVariant.recipientTitleSize) ?? font
        }
        let titleWidth = recipient ? nativeLabelWidth(of: title) : variant.titleWidth(for: title)
        let detailWidth = switch variant {
        case .completion: bounds.width
        case .poll, .recipient, .receipt: nativeLabelWidth(of: detail)
        default: detail.intrinsicContentSize.width
        }
        let sizes = variant.frames(
            in: bounds, role: role, hasLeading: leading != nil,
            titleWidth: titleWidth, detailWidth: detail.isHidden ? nil : detailWidth,
            rtl: userInterfaceLayoutDirection == .rightToLeft, leadingWidth: leadingWidth)
        if let leading { leading.frame = variant.leadingFrame(sizes.leading, for: leading) }
        if let subtitle {
            let height = subtitle.intrinsicContentSize.height
            title.frame = sizes.title.offsetBy(dx: 0, dy: -(height / 2).rounded())
            subtitle.frame = CGRect(x: title.frame.minX, y: title.frame.maxY, width: title.frame.width, height: height)
        } else {
            title.frame = sizes.title
        }
        detail.frame = sizes.detail
    }

    /// Creates the native glyph label for a completion that uses emoji instead of an image.
    package static func emoji(_ value: String, font: NSFont) -> NSTextField {
        let label = NSTextField(labelWithString: value)
        label.font = font
        label.alignment = .center
        label.isHidden = value.isEmpty
        label.setAccessibilityElement(false)
        return label
    }

    /// The width a recipient row needs to show its name and its address whole: its insets, its picture and the gaps
    /// around the two labels (C-81 A45: two people of one long name were told apart only by addresses cut short).
    package var recipientFittingWidth: CGFloat {
        let picture = leading == nil ? 0 : variant.leadingSide + CompactListRowVariant.completionGap
        let address = detail.isHidden ? 0 : CompactListRowVariant.recipientGap + nativeLabelWidth(of: detail)
        return 2 * CompactListRowVariant.recipientInset + picture + nativeLabelWidth(of: title) + address
    }

    /// Measures the untruncated text with its final attributes and reserves the cell's drawing insets.
    private func nativeLabelWidth(of label: NSTextField) -> CGFloat {
        ceil(label.attributedStringValue.size().width) + Self.labelPadding
    }
}
