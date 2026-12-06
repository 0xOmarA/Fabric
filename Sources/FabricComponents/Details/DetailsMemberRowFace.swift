package import AppKit

/// The measured columns shared by Members rows, invitations and requests.
nonisolated package enum DetailsMemberRowMetrics {
    /// The list's standard row pitch.
    package static let height: CGFloat = 60
    /// The shared member portrait column.
    package static let picture = StandardRowGeometry.avatarSide
    /// The More control is the same size whether reached by pointer or keyboard.
    package static let accessory: CGFloat = 26
    /// The continuous corners of a request or member accessory.
    package static let actionRadius: CGFloat = 6
    /// The clearance before More, also reserved at rest.
    static let accessoryGap: CGFloat = 10
    /// The More menu’s clearance from the native button.
    package static let menuGap: CGFloat = 4
    /// Picture-to-name and text-to-trailing-control clearance.
    package static let gutter: CGFloat = 12
    /// The separation between name and secondary line.
    static let detailGap: CGFloat = 2
    /// Natural line fragment inset in a native label.
    static let labelInset: CGFloat = 2
    /// The verification mark's inline box.
    package static let seal: CGFloat = 14
    /// The template artwork's size inside the verification box.
    package static let sealGlyph: CGFloat = 13
    /// Lift from the name's baseline.
    package static let sealLift: CGFloat = -2
    /// The dot and ring occupy the same footprint.
    package static let presence: CGFloat = 9
    /// The line weight of the away ring.
    static let ring: CGFloat = 1.6
    /// Layout tolerance for the tool tip at a clipped seal.
    static let clippingTolerance: CGFloat = 0.5
}

/// The member name, portrait, optional detail and trailing controls share one fitted row.
package final class DetailsMemberRowFace: NSView {
    /// The list's leading and trailing inset.
    private let inset: CGFloat
    /// The person's or invitation's portrait slot.
    private let portrait: NSView
    /// The fitted primary line.
    package let memberName: NSTextField
    /// An optional request or invitation detail.
    package let memberDetail: NSTextField
    /// The request time stays visible when its note is clipped.
    package let memberTime: NSTextField?
    /// The optional trailing member role.
    private let role: NSTextField?
    /// More keeps its slot even when it is hidden.
    private let more: NSView?
    /// A trailing action cluster reports its content edge after placing its own controls.
    private let fitActions: (CGFloat, CGFloat) -> CGFloat
    /// The verification tooltip's fitted target.
    private let sealTip: NSView?
    /// The width of the name and suffix before the verification mark, when present.
    private var textBeforeSeal: CGFloat?
    /// The most lines the detail wraps to: one cuts it at its end; a request's reason takes more, so the words the
    /// requester wrote are read whole at the decision (C-110), the row growing to hold them (`fittingHeight(width:)`).
    package var detailLines = 1 {
        didSet {
            guard detailLines != oldValue else { return }
            memberDetail.maximumNumberOfLines = detailLines
            memberDetail.lineBreakMode = detailLines > 1 ? .byWordWrapping : .byTruncatingTail
            memberDetail.cell?.truncatesLastVisibleLine = true
            needsLayout = true
        }
    }

    /// Binds already-styled portrait and native controls for a row.
    package init(
        inset: CGFloat, portrait: NSView, name: NSTextField, detail: NSTextField, time: NSTextField? = nil, role: NSTextField? = nil, more: NSView? = nil,
        sealTip: NSView? = nil, actions: NSView? = nil, fitActions: @escaping (CGFloat, CGFloat) -> CGFloat = { edge, _ in edge }
    ) {
        self.inset = inset
        self.portrait = portrait
        memberName = name
        memberDetail = detail
        memberTime = time
        self.role = role
        self.more = more
        self.sealTip = sealTip
        self.fitActions = fitActions
        super.init(frame: .zero)
        for part in [portrait, name, detail, time, role, more, actions, sealTip] as [NSView?] {
            if let part { addSubview(part) }
        }
        for label in [name, detail, time, role].compactMap({ $0 }) {
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            label.cell?.truncatesLastVisibleLine = true
        }
        sealTip?.setAccessibilityElement(false)
    }

    /// The row is assembled from its native parts in code.
    package required init?(coder: NSCoder) { nil }

    /// Composes the member's native name and aligns the tooltip with any verification seal.
    package func showName(
        _ name: String, suffix: String?, aside: (text: String, ink: NSColor)? = nil, font: NSFont, ink: NSColor,
        seal: (image: NSImage, ink: NSColor)?, presence: (online: Bool, ink: NSColor)?
    ) {
        var marks: [ProfileIdentityName.Mark] = []
        if let seal {
            let side = DetailsMemberRowMetrics.seal
            let box = CGRect(x: 0, y: DetailsMemberRowMetrics.sealLift, width: side, height: side)
            marks.append(.init(image: seal.image, bounds: box, separated: true, ink: seal.ink))
            let before = (suffix.map { name + " " + $0 } ?? name) + (aside.map { " " + $0.text } ?? "")
            textBeforeSeal = NSAttributedString(string: before + " ", attributes: [.font: font]).size().width
        } else {
            textBeforeSeal = nil
        }
        if let presence {
            let leading = NSAttributedString(string: "  ", attributes: [.font: font]).size().width
            let image = DetailsInlinePresence.image(filled: presence.online, ink: presence.ink, leading: leading)
            marks.append(.init(image: image, bounds: CGRect(origin: .zero, size: image.size)))
        }
        memberName.attributedStringValue = ProfileIdentityName.text(name, suffix: suffix, aside: aside, font: font, ink: ink, marks: marks)
        needsLayout = true
    }

    /// Measures from the row's top and leading edge.
    override package var isFlipped: Bool { true }

    /// The row's height at `width`: the standard pitch, taller by the detail's lines past its first when it wraps.
    package func fittingHeight(width: CGFloat) -> CGFloat {
        let column = textColumn(width: width, height: DetailsMemberRowMetrics.height)
        let detail = detailSize(width: column.width - timeReserve(width: column.width))
        let line = Self.natural(memberDetail).height
        return DetailsMemberRowMetrics.height + max(detail.height - line, 0)
    }

    /// Places the trailing More, actions and role for a row `width` wide and `height` tall; answers where the name and
    /// detail column starts and how wide it is.
    private func textColumn(width rowWidth: CGFloat, height: CGFloat) -> (leading: CGFloat, width: CGFloat, trailing: CGFloat) {
        let side = DetailsMemberRowMetrics.picture
        portrait.frame = CGRect(x: inset, y: (height - side) / 2, width: side, height: side)
        var trailing = rowWidth - inset
        if let more {
            let side = DetailsMemberRowMetrics.accessory
            more.frame = CGRect(x: trailing - side, y: (height - side) / 2, width: side, height: side)
            trailing = more.frame.minX - DetailsMemberRowMetrics.accessoryGap
        }
        trailing = fitActions(trailing, height)
        if let role {
            role.isHidden = role.stringValue.isEmpty
            if !role.isHidden {
                let size = Self.natural(role)
                Self.seat(role, CGRect(x: trailing - size.width, y: (height - size.height) / 2, width: size.width, height: size.height))
                trailing = role.frame.minX - DetailsMemberRowMetrics.gutter
            }
        }
        let leading = portrait.frame.maxX + DetailsMemberRowMetrics.gutter
        return (leading, max(trailing - leading, 0), trailing)
    }

    /// The width the time keeps beside the detail in a column `width` wide, zero without a time.
    private func timeReserve(width: CGFloat) -> CGFloat {
        guard let memberTime, !memberTime.stringValue.isEmpty else { return 0 }
        return min(width, Self.natural(memberTime).width) + DetailsMemberRowMetrics.gutter
    }

    /// The detail's size at `width`: one line, or wrapped to at most `detailLines` lines.
    private func detailSize(width: CGFloat) -> CGSize {
        let line = Self.natural(memberDetail)
        guard detailLines > 1, !memberDetail.stringValue.isEmpty, width > 0 else {
            return line
        }
        let wrapped = memberDetail.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? line.height
        return CGSize(width: width, height: min(wrapped.rounded(.up), line.height * CGFloat(detailLines)))
    }

    /// Fits the photo, names and actions without moving the name or role on hover.
    override package func layout() {
        super.layout()
        let height = bounds.height
        let column = textColumn(width: bounds.width, height: height)
        let leading = column.leading
        let width = column.width
        let trailing = column.trailing
        let name = Self.natural(memberName)
        memberDetail.isHidden = memberDetail.stringValue.isEmpty
        var fittedTime = CGSize.zero
        if let memberTime {
            memberTime.isHidden = memberTime.stringValue.isEmpty
            if !memberTime.isHidden {
                let time = Self.natural(memberTime)
                fittedTime = CGSize(width: min(width, time.width), height: time.height)
            }
        }
        let reserved = fittedTime.width > 0 ? fittedTime.width + DetailsMemberRowMetrics.gutter : 0
        let detail = detailSize(width: max(width - reserved, 0))
        let lineHeight = max(memberDetail.isHidden ? 0 : detail.height, fittedTime.height)
        let detailHeight = lineHeight > 0 ? lineHeight + DetailsMemberRowMetrics.detailGap : 0
        let top = ((height - name.height - detailHeight) / 2).rounded()
        Self.seat(memberName, CGRect(x: leading, y: top, width: min(name.width, width), height: name.height))
        let detailTop = memberName.frame.maxY + DetailsMemberRowMetrics.detailGap
        if !memberDetail.isHidden {
            Self.seat(memberDetail, CGRect(x: leading, y: detailTop, width: max(width - reserved, 0), height: detail.height))
        }
        if fittedTime.width > 0, let memberTime {
            let x = memberDetail.isHidden ? leading : trailing - fittedTime.width
            Self.seat(memberTime, CGRect(origin: CGPoint(x: x, y: detailTop), size: fittedTime))
        }
        if let sealTip, let textBeforeSeal {
            let frame = CGRect(x: leading + DetailsMemberRowMetrics.labelInset + textBeforeSeal, y: top,
                               width: DetailsMemberRowMetrics.seal, height: memberName.frame.height).integral
            sealTip.isHidden = frame.maxX > memberName.frame.maxX + DetailsMemberRowMetrics.clippingTolerance
            Self.seat(sealTip, frame)
        } else {
            sealTip?.isHidden = true
        }
    }

    /// A label's single-line size, measured without resizing it: a layout pass that resized a label and then gave it a
    /// narrower frame changed its frame on every pass, and AppKit ended the app for a layout that never settled.
    private static func natural(_ label: NSTextField) -> CGSize {
        let size = label.cell?.cellSize ?? label.intrinsicContentSize
        return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }

    /// Gives `view` its frame only when it changes, so placing a row leaves its window's layout settled.
    private static func seat(_ view: NSView, _ frame: CGRect) {
        if view.frame != frame {
            view.frame = frame
        }
    }

    /// Retakes the fitted marks and text in the host appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

/// Supplies the two existing presence states for the inline identity mark.
@MainActor
package enum DetailsInlinePresence {
    /// Returns a template-sized mark with its optional leading space baked into the image.
    package static func image(filled: Bool, ink: NSColor, side: CGFloat = DetailsMemberRowMetrics.presence, leading: CGFloat = 0) -> NSImage {
        NSImage(size: CGSize(width: leading + side, height: side), flipped: false) { _ in
            let rect = CGRect(x: leading, y: 0, width: side, height: side)
            if filled {
                ink.setFill()
                NSBezierPath(ovalIn: rect).fill()
            } else {
                let line = DetailsMemberRowMetrics.ring
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: line / 2, dy: line / 2))
                ring.lineWidth = line
                ink.setStroke()
                ring.stroke()
            }
            return true
        }
    }
}
