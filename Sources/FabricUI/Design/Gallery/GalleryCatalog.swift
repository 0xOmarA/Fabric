package import AppKit
internal import FabricStrings
internal import SwiftUI

/// The sheets of the component gallery: one per component (or token table), each laying out every state of it.
nonisolated package enum GallerySheet: String, CaseIterable, Sendable {
    /// C1: every avatar size with every face, badges and the pinned shadow.
    case avatars = "C1-avatars"
    /// C1: composites in every backing, and the single-member case.
    case composites = "C1-composites"
    /// C1: the eight room monogram hues.
    case roomMonograms = "C1-room-monograms"
    /// C3: the three marks, unselected and selected.
    case unreadMarks = "C3-unread-marks"
    /// C5: every variant, side and run position at scale 1.0.
    case bubbles = "C5-bubbles"
    /// C5: the same at scale 2.0 (26 pt text).
    case bubblesLarge = "C5-bubbles-scale-2"
    /// C5: selected, pending and focused on both sides, right to left and the sent gradient down the visible transcript.
    case bubbleStates = "C5-bubble-states"
    /// 2.8: the six tapback glyphs in others' and own badge colours, on stand-in tiles (the badge's shape is C9's).
    case tapbackGlyphs = "tapback-glyphs"
    /// C15: glass circles of every size and the new-messages capsule.
    case glassControls = "C15-glass-controls"
    /// C18: the two form layouts.
    case forms = "C18-forms"
    /// C20: content cards.
    case contentCards = "C20-content-cards"
    /// C21: text-only and symbol empty states.
    case emptyStates = "C21-empty-states"
    /// C21: skeletons.
    case skeletons = "C21-skeletons"
    /// 2.2: every text role.
    case typography = "tokens-typography"
    /// 2.6: every colour role.
    case colours = "tokens-colours"
    /// 2.8: every symbol role.
    case symbols = "tokens-symbols"
}

/// One cell of a gallery sheet: the state's name and the view that draws it.
@MainActor
package struct GalleryCell {
    /// The state's name, unique within its sheet.
    package let state: String
    /// The view drawing the state.
    package let view: NSView
    /// The background the cell sits on.
    package let background: GalleryBackground
}

/// What a cell's component sits on.
nonisolated package enum GalleryBackground: Sendable, Hashable {
    /// The transcript (`transcriptBackground`).
    case transcript
    /// The window background (sidebar, panels, forms).
    case window
    /// The selected row's fill (the selection material renders as `systemBlue` offscreen, DESIGN.md 5.4).
    case selection
}

/// The component gallery (DESIGN.md 4.3 W14.1, 5.3 set A): every component of W14.1 in every state, built from the
/// production components with fixed sample content, for the render matrix and the critic.
///
/// ```swift
/// let cells = ComponentGallery.cells(of: .bubbles, appearance: .dark, options: .standard)
/// ```
@MainActor
package enum ComponentGallery {
    /// The cells of `sheet` drawn in `appearance` with `options`.
    package static func cells(of sheet: GallerySheet, appearance: DesignAppearance, options: DisplayOptions) -> [GalleryCell] {
        switch sheet {
        case .avatars: avatarCells()
        case .composites: compositeCells()
        case .roomMonograms: roomMonogramCells()
        case .unreadMarks: unreadCells()
        case .bubbles: bubbleCells(scale: .standard, appearance: appearance, options: options)
        case .bubblesLarge: bubbleCells(scale: .size26, appearance: appearance, options: options)
        case .bubbleStates: bubbleStateCells(appearance: appearance, options: options)
        case .tapbackGlyphs: tapbackCells(appearance: appearance)
        case .glassControls: glassCells()
        case .forms: formCells()
        case .contentCards: cardCells(options: options)
        case .emptyStates: emptyCells()
        case .skeletons: skeletonCells(options: options)
        case .typography: typographyCells()
        case .colours: colourCells(appearance: appearance)
        case .symbols: symbolCells()
        }
    }

    /// Every state a sheet must show, by the enumerations that define the component's states; the gallery test checks
    /// each is drawn.
    package static func requiredStates(of sheet: GallerySheet) -> [String] {
        switch sheet {
        case .avatars:
            AvatarSize.allCases.flatMap { size in GalleryFace.allCases.map { "\(size.rawValue)-\($0.rawValue)" } }
                + ["40-badge-face", "40-badge-symbol", "72-pinned-shadow"]
        case .composites:
            CompositeBacking.allCases.flatMap { backing in compositeDiameters.map { "\(Int($0))-\(backing)" } } + ["40-single-member"]
        case .roomMonograms:
            FabricColor.roomMonogramPalette.map(\.rawValue)
        case .unreadMarks:
            UnreadMark.allCases.flatMap { mark in MarkEmphasis.allCases.map { "\(mark)-\($0)" } }
        case .bubbles, .bubblesLarge:
            GalleryBubble.allCases.flatMap { bubble in
                bubble.sides.flatMap { side in RunPosition.allCases.map { bubble.state(side: side, position: $0) } }
            }
        case .bubbleStates:
            BubbleSide.allCases.flatMap { side in
                BubbleSelection.allCases.flatMap { selection in BubbleWaiting.allCases.map { "\(side)-\(selection)-\($0)" } }
            }
                + BubbleSide.allCases.map { "focus-\($0)" } + BubbleSide.allCases.map { "rtl-\($0)" }
                + GradientSample.allCases.map { "gradient-\($0.rawValue)" }
                + OwnBubbleKind.allCases.map { "gradient-column-\($0)" }
        case .tapbackGlyphs:
            ClassicTapback.allCases.flatMap { glyph in TapbackOwnership.allCases.map { "\(glyph.rawValue)-\($0)" } }
        case .glassControls:
            GlassCircleSize.allCases.map { "circle-\($0.rawValue)" } + ["go-up", "mention", "new-messages-1", "new-messages-12"]
        case .forms:
            FormLayout.allCases.map { "\($0)" }
        case .contentCards:
            GalleryCard.allCases.map(\.rawValue)
        case .emptyStates:
            ["text-title", "text-title-body", "text-title-body-buttons", "symbol-search", "symbol-empty-list"]
        case .skeletons:
            SkeletonKind.allCases.map { "\($0)" }
        case .typography:
            TextRole.allCases.map(\.rawValue) + [monogramState]
        case .colours:
            ColourRole.allCases.map(\.rawValue)
        case .symbols:
            SymbolRole.allCases.map(\.rawValue)
        }
    }

    /// Avatars of every size and face, badges and the pinned shadow.
    private static func avatarCells() -> [GalleryCell] {
        var cells: [GalleryCell] = []
        for size in AvatarSize.allCases {
            for face in GalleryFace.allCases {
                let avatar = AvatarView(size: size)
                avatar.show(face.face(diameter: size.diameter))
                cells.append(GalleryCell(state: "\(size.rawValue)-\(face.rawValue)", view: avatar, background: .transcript))
            }
        }
        let faceBadge = AvatarView(size: .size40)
        faceBadge.show(GalleryFace.initials.face(diameter: 40))
        faceBadge.show(.face(GalleryFace.room.face(diameter: 16)))
        let symbolBadge = AvatarView(size: .size40)
        symbolBadge.show(GalleryFace.room.face(diameter: 40))
        symbolBadge.show(.symbol(.verified))
        let pinned = AvatarView(size: .size72)
        pinned.show(GalleryFace.initials.face(diameter: 72))
        pinned.pinnedShadow = .pinned
        cells.append(GalleryCell(state: "40-badge-face", view: faceBadge, background: .window))
        cells.append(GalleryCell(state: "40-badge-symbol", view: symbolBadge, background: .window))
        cells.append(GalleryCell(state: "72-pinned-shadow", view: pinned, background: .window))
        return cells
    }

    /// The diameters composites appear at: compact and standard rows, the title chip (40, whose large member circle is
    /// 22 [M 9]), the details header and the pinned grid.
    private static let compositeDiameters: [CGFloat] = [
        FabricMetric[.rowAvatarCompact], FabricMetric[.titleChipComposite], FabricMetric[.detailsComposite], FabricMetric[.pinnedAvatar],
    ]

    /// Composites at the sizes they appear at, in every backing, and the single-member case.
    private static func compositeCells() -> [GalleryCell] {
        var cells: [GalleryCell] = []
        for backing in CompositeBacking.allCases {
            for diameter in compositeDiameters {
                let composite = CompositeAvatarView(diameter: diameter, backing: backing)
                composite.show(members: [GalleryFace.initials.face(diameter: 40), GalleryFace.secondInitials.face(diameter: 40)])
                let background: GalleryBackground = backing == .selectedPin ? .selection : .window
                composite.ringColour = background.colour
                cells.append(GalleryCell(state: "\(Int(diameter))-\(backing)", view: composite, background: background))
            }
        }
        let single = CompositeAvatarView(diameter: 40, backing: .none)
        single.show(members: [GalleryFace.initials.face(diameter: 40)])
        cells.append(GalleryCell(state: "40-single-member", view: single, background: .window))
        return cells
    }

    /// The room monogram in each of the eight hues.
    private static func roomMonogramCells() -> [GalleryCell] {
        FabricColor.roomMonogramPalette.enumerated().map { index, hue in
            let avatar = AvatarView(size: .size40)
            avatar.show(.monogram(.initials("FC"), .room(paletteIndex: index)))
            return GalleryCell(state: hue.rawValue, view: avatar, background: .window)
        }
    }

    /// The three unread marks, on an unselected row and on the selection, each in the leading part of a row so its
    /// 19 pt centre (M12) shows against the row's edge, the selection's edge and the avatar.
    private static func unreadCells() -> [GalleryCell] {
        UnreadMark.allCases.flatMap { mark in
            MarkEmphasis.allCases.map { emphasis in
                GalleryCell(state: "\(mark)-\(emphasis)", view: UnreadRowSampleView(mark: mark, emphasis: emphasis), background: .window)
            }
        }
    }

    /// Every bubble variant on each side it appears on, at every run position.
    private static func bubbleCells(scale: TranscriptScale, appearance: DesignAppearance, options: DisplayOptions) -> [GalleryCell] {
        GalleryBubble.allCases.flatMap { bubble in
            bubble.sides.flatMap { side in
                RunPosition.allCases.map { position in
                    let view = GalleryBubbleView(
                        bubble: bubble.style(side: side, position: position, scale: scale, appearance: appearance), text: bubble.text, options: options)
                    return GalleryCell(state: bubble.state(side: side, position: position), view: view, background: .transcript)
                }
            }
        }
    }

    /// Selected, pending and focused bubbles on both sides, right-to-left tails, and the sent gradient down a visible
    /// transcript.
    private static func bubbleStateCells(appearance: DesignAppearance, options: DisplayOptions) -> [GalleryCell] {
        var cells: [GalleryCell] = []
        for side in BubbleSide.allCases {
            let bubble: GalleryBubble = side == .sent ? .sent : .received
            for selection in BubbleSelection.allCases {
                for waiting in BubbleWaiting.allCases {
                    var style = bubble.style(side: side, position: .single, scale: .standard, appearance: appearance)
                    style.selection = selection
                    style.waiting = waiting
                    cells.append(
                        GalleryCell(
                            state: "\(side)-\(selection)-\(waiting)", view: GalleryBubbleView(bubble: style, text: bubble.text, options: options),
                            background: .transcript))
                }
            }
        }
        for side in BubbleSide.allCases {
            let bubble: GalleryBubble = side == .sent ? .sent : .received
            let style = bubble.style(side: side, position: .single, scale: .standard, appearance: appearance)
            cells.append(
                GalleryCell(
                    state: "focus-\(side)", view: GalleryBubbleView(bubble: style, text: bubble.text, options: options, focus: .focused),
                    background: .transcript))
        }
        for side in BubbleSide.allCases {
            let bubble: GalleryBubble = side == .sent ? .sent : .received
            var style = bubble.style(side: side, position: .single, scale: .standard, appearance: appearance)
            style.direction = .rightToLeft
            cells.append(GalleryCell(state: "rtl-\(side)", view: GalleryBubbleView(bubble: style, text: bubble.text, options: options), background: .transcript))
        }
        for sample in GradientSample.allCases {
            var style = GalleryBubble.sent.style(side: .sent, position: .single, scale: .standard, appearance: appearance)
            let stops = BubblePalette.stops(
                frameMinY: sample.fraction * 700, frameMaxY: sample.fraction * 700 + 32, visibleTop: 0, visibleHeight: 732, kind: .sent,
                appearance: appearance)
            style.variant = .own(.sent, stops)
            cells.append(
                GalleryCell(
                    state: "gradient-\(sample.rawValue)", view: GalleryBubbleView(bubble: style, text: GalleryBubble.sent.text, options: options),
                    background: .transcript))
        }
        for kind in OwnBubbleKind.allCases {
            cells.append(
                GalleryCell(
                    state: "gradient-column-\(kind)", view: GradientColumnView(kind: kind, appearance: appearance, options: options),
                    background: .transcript))
        }
        return cells
    }

    /// The six classic glyphs on another's grey badge and on one's own blue badge.
    private static func tapbackCells(appearance: DesignAppearance) -> [GalleryCell] {
        ClassicTapback.allCases.flatMap { glyph in
            TapbackOwnership.allCases.map { ownership in
                GalleryCell(
                    state: "\(glyph.rawValue)-\(ownership)", view: TapbackGlyphSample(glyph: glyph, ownership: ownership, appearance: appearance),
                    background: .transcript)
            }
        }
    }

    /// Glass circles of every size, the floating buttons and the new-messages capsule.
    private static func glassCells() -> [GalleryCell] {
        var cells = GlassCircleSize.allCases.map { size in
            GalleryCell(state: "circle-\(size.rawValue)", view: GlassCircleButton(size: size, symbol: .add, label: "Add"), background: .transcript)
        }
        cells.append(GalleryCell(state: "go-up", view: GlassCircleButton(size: .size32, symbol: .goUp, label: FloatingJump.goUp.label), background: .transcript))
        cells.append(
            GalleryCell(state: "mention", view: GlassCircleButton(size: .size32, symbol: .mention, label: FloatingJump.mention.label), background: .transcript))
        cells.append(GalleryCell(state: "new-messages-1", view: NewMessagesCapsule(count: 1), background: .transcript))
        cells.append(GalleryCell(state: "new-messages-12", view: NewMessagesCapsule(count: 12), background: .transcript))
        return cells
    }

    /// A sample form in each C18 layout, hosted as the forms packages host theirs (`FormHosting.host`) and shown at the
    /// preferred content size its controller reports, so the form takes its own height and never scrolls.
    private static func formCells() -> [GalleryCell] {
        FormLayout.allCases.map { layout in
            let controller = FormHosting.host(GallerySampleForm(layout: layout), layout: layout)
            let view = controller.view
            let width = formWidth(layout)
            view.frame = CGRect(x: 0, y: 0, width: width, height: 1)
            view.layoutSubtreeIfNeeded()
            view.frame = CGRect(x: 0, y: 0, width: width, height: controller.preferredContentSize.height.rounded(.up))
            return GalleryCell(state: "\(layout)", view: view, background: .window)
        }
    }

    /// The width a sample form is shown at: a Settings pane's `formWidth`, or a sheet's.
    private static func formWidth(_ layout: FormLayout) -> CGFloat {
        switch layout {
        case .settingsColumns: FabricMetric[.formWidth]
        case .groupedSheet: 460
        }
    }

    /// The content cards of C20's uses.
    private static func cardCells(options: DisplayOptions) -> [GalleryCell] {
        GalleryCard.allCases.map { card in
            let view = ContentCardView(content: card.content, options: options)
            view.frame = CGRect(origin: .zero, size: view.fittingSize(forWidth: 520))
            return GalleryCell(state: card.rawValue, view: view, background: .transcript)
        }
    }

    /// Text-only and symbol empty states.
    private static func emptyCells() -> [GalleryCell] {
        let buttons = [CardButton(title: "Show All", role: .secondary) {}, CardButton(title: "Remove", role: .destructive) {}]
        let states: [(String, NSView)] = [
            ("text-title", TextOnlyEmptyStateView(title: "No Conversation Selected", body: nil, buttons: [])),
            ("text-title-body", TextOnlyEmptyStateView(title: "No Messages", body: "Messages you receive appear here.", buttons: [])),
            ("text-title-body-buttons", TextOnlyEmptyStateView(title: "Conversation Unavailable", body: "This conversation can't be shown.", buttons: buttons)),
            ("symbol-search", FabricUnavailableView.hosting(.search)),
            ("symbol-empty-list", FabricUnavailableView.hosting(.empty(title: "No Mentions", symbol: .mention, description: "Messages that mention you appear here."))),
        ]
        return states.map { state, view in
            view.frame = CGRect(x: 0, y: 0, width: 420, height: 220)
            return GalleryCell(state: state, view: view, background: state.hasPrefix("symbol") ? .window : .transcript)
        }
    }

    /// The row and bubble skeletons.
    private static func skeletonCells(options: DisplayOptions) -> [GalleryCell] {
        SkeletonKind.allCases.map { kind in
            let skeleton = SkeletonView(kind: kind)
            skeleton.options = options
            return GalleryCell(state: "\(kind)", view: skeleton, background: kind == .row ? .window : .transcript)
        }
    }

    /// Every text role, set in its own font and colour role, and the monogram's initials on a 72 pt avatar (the
    /// monogram's size is a share of the avatar's, so it is shown on one).
    private static func typographyCells() -> [GalleryCell] {
        let roles = TextRole.allCases.map { role in
            let style = role.style
            let field = NSTextField(labelWithString: "\(role.rawValue) \(Int(style.pointSize)) \(style.weight.rawValue)")
            field.font = FabricFont.font(role)
            field.textColor = FabricColor.color(role.colour)
            field.sizeToFit()
            return GalleryCell(state: role.rawValue, view: field, background: .window)
        }
        let monogram = AvatarView(size: .size72)
        monogram.show(GalleryFace.initials.face(diameter: 72))
        return roles + [GalleryCell(state: monogramState, view: monogram, background: .window)]
    }

    /// The typography sheet's monogram cell.
    private static let monogramState = "monogram"

    /// A swatch of every colour role.
    private static func colourCells(appearance: DesignAppearance) -> [GalleryCell] {
        ColourRole.allCases.map { role in
            GalleryCell(state: role.rawValue, view: ColourSwatchView(role: role, appearance: appearance), background: .window)
        }
    }

    /// Every symbol role.
    private static func symbolCells() -> [GalleryCell] {
        SymbolRole.allCases.map { role in
            let view = NSImageView(image: FabricSymbol.image(role, pointSize: 17) ?? NSImage())
            view.contentTintColor = FabricColor.color(.label)
            view.frame = CGRect(x: 0, y: 0, width: 28, height: 28)
            return GalleryCell(state: role.rawValue, view: view, background: .window)
        }
    }
}

extension GalleryBackground {
    /// The colour the cell's background is filled with.
    @MainActor
    package var colour: NSColor {
        switch self {
        case .transcript: FabricColor.color(.transcriptBackground)
        case .window: FabricColor.color(.overlayOpaque)
        case .selection: SystemColour.systemBlue.color
        }
    }
}

/// The faces the gallery shows avatars with.
nonisolated package enum GalleryFace: String, CaseIterable, Sendable {
    /// A person's initials.
    case initials
    /// Another person's initials.
    case secondInitials = "second-initials"
    /// A person without a name.
    case person
    /// A room without a name.
    case room
    /// A name that starts with an emoji.
    case emoji
    /// A photo.
    case photo

    /// The face at `diameter`.
    @MainActor
    package func face(diameter: CGFloat) -> AvatarFace {
        switch self {
        case .initials: .monogram(.initials("AC"), .person)
        case .secondInitials: .monogram(.initials("BM"), .person)
        case .person: .monogram(.person, .person)
        case .room: .monogram(.room, .person)
        case .emoji: .monogram(.emoji("🧗"), .person)
        case .photo: GallerySamplePhoto.face
        }
    }
}

/// A sample photo drawn in code: a soft two-colour landscape, so no image file is shipped.
@MainActor
private enum GallerySamplePhoto {
    /// The photo as an avatar face.
    static var face: AvatarFace {
        guard let image = render() else {
            return .monogram(.person, .person)
        }
        return .image(image)
    }

    /// Draws the photo: 192 pixels square, through a view's caching bitmap (no pointer API).
    static func render() -> CGImage? {
        let canvas = SampleCanvas(frame: CGRect(x: 0, y: 0, width: 192, height: 192)) { rect in
            NSGradient(starting: SRGBValue(hex: 0x8EC5FC).color, ending: SRGBValue(hex: 0xE0C3FC).color)?.draw(in: rect, angle: -90)
            SRGBValue(hex: 0x3B6E4F).color.setFill()
            NSBezierPath(ovalIn: CGRect(x: -40, y: -120, width: 280, height: 200)).fill()
        }
        return canvas.snapshot()
    }
}

/// A view that draws a closure, for sample pictures made in code.
private final class SampleCanvas: NSView {
    /// What the view draws.
    private let painter: (CGRect) -> Void

    /// A canvas of `frame` drawing `painter`.
    init(frame: CGRect, painter: @escaping (CGRect) -> Void) {
        self.painter = painter
        super.init(frame: frame)
    }

    /// Canvases are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Draws the picture.
    override func draw(_ dirtyRect: NSRect) {
        painter(bounds)
    }

    /// The picture at the view's own size.
    func snapshot() -> CGImage? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else {
            return nil
        }
        cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }
}
