package import AppKit
internal import FabricStrings

/// The title chip [C16] (DESIGN.md 3.3, 3.7): the shown conversation's 40 pt avatar over a 29 pt glass capsule holding its
/// name and a chevron, centred on the transcript, whose click toggles Details.
///
/// P1's build (4.2): the view is the centred toolbar item's own view, laid out by Auto Layout 52 pt tall (the toolbar's
/// row), and draws the chip from 7.5 pt inside it, so the capsule (44 to 73 pt from the window top) spills 21 pt below the
/// row; nothing clips it. The view never moves the window (`mouseDownCanMoveWindow` is false), its `hitTest(_:)`
/// claims only the drawn chip, and the main window hands it every left mouse-down inside the drawn chip
/// (`ShellWindow.sendEvent(_:)`), which is what lets the 21 pt below the row take clicks. The capsule is the chip's only
/// glass: the toolbar groups item glass in a container that draws none and adds no platter to a borderless view item.
///
/// ```swift
/// chip.show(TitleChipContent(name: "Design Review", avatar: .face(face), verification: .notVerified, threads: .noUnreadReplies))
/// chip.onActivate = { controller.toggleDetails() }
/// ```
package final class TitleChipView: NSView {
    /// The toolbar row the view spans.
    package static let rowHeight = FabricMetric[.toolbarRow]
    /// The avatar's top below the window's top edge.
    package static let avatarTop: CGFloat = 7.5
    /// The avatar's diameter.
    package static let avatarDiameter = FabricMetric[.titleChipAvatar]
    /// The capsule's height.
    package static let capsuleHeight = FabricMetric[.titleChipCapsule]
    /// How far the avatar's bottom overlaps the capsule's top.
    package static let overlap: CGFloat = 3.5
    /// The capsule's leading inset before the name.
    package static let leadingInset: CGFloat = 12
    /// The capsule's trailing inset after the chevron.
    package static let trailingInset: CGFloat = 10
    /// The space between the name (or its seal or dot) and the chevron.
    package static let chevronGap: CGFloat = 5
    /// The longest the name is drawn before it truncates at its tail.
    package static let nameMaximum: CGFloat = 260
    /// The unread-replies dot's diameter.
    package static let dotDiameter: CGFloat = 6
    /// The verified seal's point size.
    package static let sealSize: CGFloat = 11
    /// The chevron's point size (C16: `chevron.right` at 10 pt semibold).
    package static let chevronPointSize: CGFloat = 10

    /// The capsule's top below the window's top edge.
    package static var capsuleTop: CGFloat {
        avatarTop + avatarDiameter - overlap
    }

    /// The avatar.
    package let avatar = AvatarView(size: .size40)
    /// The member composite of a group without a photo [M 50a].
    package let composite = CompositeAvatarView(diameter: FabricMetric[.titleChipComposite], backing: .faint)
    /// The capsule's glass.
    package let capsule = NSGlassEffectView()
    /// The name.
    package let name = NSTextField(labelWithString: "")
    /// The chevron after the name.
    package let chevron = NSImageView()
    /// The verified seal after a verified person's name.
    package let seal = NSImageView()
    /// The dot before the chevron while threads have unread replies.
    package let dot = NSView()
    /// What the chip shows.
    package private(set) var content = TitleChipContent.empty
    /// Runs when the chip is clicked.
    package var onActivate: () -> Void = {}
    /// Clicks the chip took, for checks.
    package private(set) var activations = 0
    /// The width constraint the toolbar lays the item out by.
    private var widthConstraint: NSLayoutConstraint?
    /// The capsule's content (name, seal, dot, chevron).
    private let capsuleContent = NSView()

    /// An empty chip.
    package init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 120, height: Self.rowHeight))
        translatesAutoresizingMaskIntoConstraints = false
        capsule.cornerRadius = Self.capsuleHeight / 2
        name.font = FabricFont.font(.titleChipName)
        name.textColor = FabricColor.color(TextRole.titleChipName.colour)
        name.lineBreakMode = .byTruncatingTail
        name.maximumNumberOfLines = 1
        name.setAccessibilityElement(false)
        chevron.image = FabricSymbol.image(.detailsChevron, pointSize: Self.chevronPointSize, weight: .semibold)
        chevron.contentTintColor = FabricColor.color(.tertiaryLabel)
        chevron.setAccessibilityElement(false)
        seal.image = FabricSymbol.image(.verified, pointSize: Self.sealSize)
        seal.setAccessibilityElement(false)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = Self.dotDiameter / 2
        dot.setAccessibilityElement(false)
        avatar.setAccessibilityElement(false)
        composite.setAccessibilityElement(false)
        for view in [name, seal, dot, chevron] {
            capsuleContent.addSubview(view)
        }
        capsule.contentView = capsuleContent
        addSubview(capsule)
        addSubview(avatar)
        addSubview(composite)
        let height = heightAnchor.constraint(equalToConstant: Self.rowHeight)
        let width = widthAnchor.constraint(equalToConstant: 120)
        NSLayoutConstraint.activate([height, width])
        widthConstraint = width
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp(L10n.titleChipHint())
        show(.empty)
    }

    /// Chips are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `content`: the avatar or composite, the name, the seal and the dot, and resizes the item to the chip.
    package func show(_ content: TitleChipContent) {
        self.content = content
        name.stringValue = content.name
        setAccessibilityLabel(content.name)
        switch content.avatar {
        case .face(let face):
            avatar.show(face)
            avatar.isHidden = false
            composite.isHidden = true
        case .composite(let faces):
            composite.show(members: faces)
            avatar.isHidden = true
            composite.isHidden = false
        }
        seal.isHidden = content.verification != .verified
        dot.isHidden = content.threads != .unreadReplies
        widthConstraint?.constant = chipWidth
        needsLayout = true
        updateColours()
    }

    /// The width of the drawn chip: the wider of the capsule and the avatar.
    package var chipWidth: CGFloat {
        max(capsuleWidth, Self.avatarDiameter)
    }

    /// The capsule's width: the insets, the name up to 260 pt, the seal and dot when shown, the gap and the chevron.
    package var capsuleWidth: CGFloat {
        let nameWidth = min(ceil(name.intrinsicContentSize.width), Self.nameMaximum)
        var width = Self.leadingInset + nameWidth + Self.chevronGap + chevronSize.width + Self.trailingInset
        if content.verification == .verified {
            width += 3 + Self.sealSize
        }
        if content.threads == .unreadReplies {
            width += Self.dotDiameter + Self.chevronGap
        }
        return ceil(width)
    }

    /// The avatar's frame in the view (the view is 52 pt tall and not flipped).
    package var avatarFrame: NSRect {
        let diameter = Self.avatarDiameter
        return NSRect(x: (bounds.width - diameter) / 2, y: bounds.height - Self.avatarTop - diameter, width: diameter, height: diameter)
    }

    /// The capsule's frame in the view; its lower 21 pt lie below the view's bounds.
    package var capsuleFrame: NSRect {
        let width = capsuleWidth
        return NSRect(x: (bounds.width - width) / 2, y: bounds.height - Self.capsuleTop - Self.capsuleHeight, width: width, height: Self.capsuleHeight)
    }

    /// The drawn chip (avatar and capsule) in window coordinates.
    package var drawnFrameInWindow: NSRect {
        convert(avatarFrame.union(capsuleFrame), to: nil)
    }

    /// Whether `point` (in window coordinates) falls on the drawn chip: the avatar's circle or the capsule.
    package func drawnChipContains(windowPoint point: NSPoint) -> Bool {
        drawnChipContains(local: convert(point, from: nil))
    }

    /// Whether `local` (in the view's coordinates) falls on the drawn chip.
    package func drawnChipContains(local: NSPoint) -> Bool {
        let avatarCircle = NSBezierPath(ovalIn: avatarFrame)
        let capsulePath = NSBezierPath(roundedRect: capsuleFrame, xRadius: Self.capsuleHeight / 2, yRadius: Self.capsuleHeight / 2)
        return avatarCircle.contains(local) || capsulePath.contains(local)
    }

    /// Lays the avatar, the capsule and the capsule's content out.
    override package func layout() {
        super.layout()
        avatar.frame = avatarFrame
        composite.frame = avatarFrame
        let capsule = capsuleFrame
        self.capsule.frame = capsule
        capsuleContent.frame = NSRect(origin: .zero, size: capsule.size)
        let nameWidth = min(ceil(name.intrinsicContentSize.width), Self.nameMaximum)
        let nameHeight = ceil(name.intrinsicContentSize.height)
        var x = Self.leadingInset
        name.frame = NSRect(x: x, y: (capsule.height - nameHeight) / 2, width: nameWidth, height: nameHeight)
        x += nameWidth
        if content.verification == .verified {
            x += 3
            seal.frame = NSRect(x: x, y: (capsule.height - Self.sealSize) / 2, width: Self.sealSize, height: Self.sealSize)
            x += Self.sealSize
        }
        if content.threads == .unreadReplies {
            x += Self.chevronGap
            dot.frame = NSRect(x: x, y: (capsule.height - Self.dotDiameter) / 2, width: Self.dotDiameter, height: Self.dotDiameter)
            x += Self.dotDiameter
        }
        x += Self.chevronGap
        let size = chevronSize
        chevron.frame = NSRect(x: x, y: (capsule.height - size.height) / 2, width: size.width, height: size.height)
    }

    /// The whole titlebar band under the chip is the chip's: no click there drags the window.
    override package var mouseDownCanMoveWindow: Bool {
        false
    }

    /// Claims only the drawn chip, so the rest of the toolbar row keeps its own clicks. `point` is in the superview's
    /// coordinates, which the toolbar's item viewer does not flip, so the view's frame origin maps it to the view's own.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let local = NSPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        return drawnChipContains(local: local) ? self : nil
    }

    /// A click on the chip toggles Details.
    override package func mouseDown(with event: NSEvent) {
        activate()
    }

    /// VoiceOver's press.
    override package func accessibilityPerformPress() -> Bool {
        activate()
        return true
    }

    /// Re-resolves the colours for a new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColours()
    }

    /// Runs the chip's action.
    package func activate() {
        activations += 1
        onActivate()
    }

    /// The chevron's drawn size.
    private var chevronSize: NSSize {
        chevron.image?.size ?? NSSize(width: 6, height: 10)
    }

    /// The colours of the current appearance.
    private func updateColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            name.textColor = FabricColor.color(TextRole.titleChipName.colour)
            chevron.contentTintColor = FabricColor.color(.tertiaryLabel)
            dot.layer?.backgroundColor = FabricColor.color(.unread).cgColor
        }
    }
}

/// What the title chip shows.
nonisolated package struct TitleChipContent: Sendable {
    /// The conversation's name.
    package let name: String
    /// Its avatar or member composite.
    package let avatar: TitleChipAvatar
    /// Whether the person of a one-to-one conversation is verified.
    package let verification: TitleChipVerification
    /// Whether threads of the conversation have unread replies.
    package let threads: TitleChipThreads

    /// A chip's content.
    package init(name: String, avatar: TitleChipAvatar, verification: TitleChipVerification, threads: TitleChipThreads) {
        self.name = name
        self.avatar = avatar
        self.verification = verification
        self.threads = threads
    }

    /// The chip before a conversation is shown (the chip item is not in the toolbar then).
    package static let empty = TitleChipContent(
        name: "", avatar: .face(.monogram(.room, .room(paletteIndex: 0))), verification: .notVerified, threads: .noUnreadReplies)
}

/// The chip's picture.
nonisolated package enum TitleChipAvatar: Sendable {
    /// One face: a person's or a room's photo or monogram.
    case face(AvatarFace)
    /// A group's member composite on its faint disc.
    case composite([AvatarFace])
}

/// Whether the chip carries the verified seal.
nonisolated package enum TitleChipVerification: Sendable, Equatable {
    /// A verified person.
    case verified
    /// Anyone else.
    case notVerified
}

/// Whether the chip carries the unread-replies dot.
nonisolated package enum TitleChipThreads: Sendable, Equatable {
    /// Threads have unread replies.
    case unreadReplies
    /// None do.
    case noUnreadReplies
}
