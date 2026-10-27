package import QuartzCore

/// The spacing, radius and size tokens of DESIGN.md 2.3 to 2.5 that are one number.
///
/// The raw value is the token's name in the spec tables (a pair such as `bubbleInsetH` / `bubbleInsetV` is two tokens),
/// so the token test reads DESIGN.md and finds each token by it. Tokens marked "× s" scale with `TranscriptScale`.
nonisolated package enum MetricToken: String, CaseIterable, Sendable {
    /// General spacing, 2 pt.
    case space2
    /// General spacing, 4 pt.
    case space4
    /// General spacing, 6 pt.
    case space6
    /// General spacing, 8 pt.
    case space8
    /// General spacing, 12 pt.
    case space12
    /// General spacing, 16 pt.
    case space16
    /// General spacing, 20 pt.
    case space20
    /// General spacing, 24 pt.
    case space24
    /// General spacing, 32 pt.
    case space32
    /// Transcript edge to the bubble body, each side.
    case transcriptMargin
    /// Text inside a bubble, horizontally.
    case bubbleInsetH
    /// Text inside a bubble, vertically.
    case bubbleInsetV
    /// How far the curled tail hangs below the body.
    case tailDrop
    /// The tail tip inward from the body's sender-side edge.
    case tailInset
    /// The 28 pt transcript avatar to the bubble body.
    case avatarToBubble
    /// Between bubbles of one run.
    case runInnerGap
    /// Between runs, and between tailed messages of one sender.
    case runGap
    /// The sender name's descender line to the first bubble.
    case nameToBubble
    /// The sender name's leading edge from the bubble's leading edge.
    case nameInset
    /// Above a date line.
    case timeLineAbove
    /// Below a date line.
    case timeLineBelow
    /// Event time line baseline to the event line baseline.
    case eventLinePitch
    /// Conversation header to the first date line.
    case headerToTimeLine
    /// Bubble body bottom to the status line's top.
    case statusAbove
    /// Status line trailing edge inside the bubble body's trailing edge.
    case statusTrailingInset
    /// A tapback badge's centre above the bubble's top edge.
    case tapbackRise
    /// A tapback badge's centre inside the bubble's corner away from the sender.
    case tapbackInset
    /// Centre-to-centre pitch of stacked badges.
    case tapbackStep
    /// Minimum gap between a reacted bubble's top and the item above.
    case tapbackClearance
    /// Composer to the transcript's sides and bottom.
    case composerMargin
    /// Between plus, field and emoji; the glass container's spacing.
    case composerGap
    /// Search field to the sidebar edges.
    case sidebarInset
    /// Search field bottom to the pinned avatars.
    case pinnedTop
    /// Pinned names to the first row.
    case pinnedBottom
    /// Pinned avatar bottom to the name's cap top.
    case pinnedNameGap
    /// Sidebar edge to the row avatar.
    case rowAvatarLeading
    /// Sidebar edge to the name and preview column.
    case rowTextLeading
    /// Time, `bell.slash` and separator end to the sidebar's trailing edge.
    case rowTrailing
    /// Selection fill to the sidebar edges.
    case rowSelectionInset
    /// Sidebar edge to the unread mark's centre.
    case unreadCentreX
    /// Details content to the column edges.
    case panelInset
    /// Between grouped boxes.
    case boxGap
    /// Between member grid avatars.
    case memberGap
    /// Between details action circles.
    case actionGap
    /// Settings window content width.
    case formWidth
    /// A text-only empty state's title baseline to the top of its body's capitals.
    case emptyTitleToBody
    /// The bubble radius before the half-height cap (`bubbleRadius(height:scale:)`).
    case bubbleRadius
    /// The composer field and the edit field.
    case glassFieldRadius
    /// Image previews inside the composer.
    case draftPreviewRadius
    /// File and link cards.
    case cardRadius
    /// The smallest radius a grouped box's concentric corner may take.
    case boxRadius
    /// The selected pinned tile.
    case pinTileRadius
    /// The tapback attribution panel.
    case attributionRadius
    /// The call window's self view.
    case selfViewRadius
    /// Code blocks, inline code and the reply quote's thumbnail.
    case codeRadius
    /// A content card's corners (C20).
    case contentCardRadius
    /// The default sidebar width.
    case sidebarWidth
    /// The narrowest regular sidebar; below it the sidebar snaps to the narrow layout.
    case sidebarWidthMinimum
    /// The widest sidebar.
    case sidebarWidthMaximum
    /// The narrow sidebar.
    case sidebarWidthNarrow
    /// The transcript's minimum width.
    case contentMinimum
    /// The default inspector width.
    case inspectorWidth
    /// The narrowest inspector.
    case inspectorWidthMinimum
    /// The widest inspector.
    case inspectorWidthMaximum
    /// The toolbar row.
    case toolbarRow
    /// A toolbar circle (the system's size).
    case toolbarButton
    /// The search field's height.
    case searchFieldHeight
    /// The composer's plus and emoji circles.
    case composerCircle
    /// The composer field at one line.
    case composerFieldHeight
    /// The composer field's tallest size with draft previews.
    case composerFieldMaximum
    /// A standard conversation row.
    case rowHeight
    /// A compact conversation row.
    case rowHeightCompact
    /// A standard row's avatar.
    case rowAvatar
    /// A compact row's avatar.
    case rowAvatarCompact
    /// A row of the narrow sidebar.
    case narrowRowHeight
    /// Low Priority and subspace headers.
    case groupRowHeight
    /// A pinned avatar.
    case pinnedAvatar
    /// Pinned grid column pitch.
    case pinnedPitch
    /// A transcript avatar (groups only).
    case transcriptAvatar
    /// The title chip's avatar.
    case titleChipAvatar
    /// The title chip's capsule height.
    case titleChipCapsule
    /// The title chip's group composite.
    case titleChipComposite
    /// The details avatar of a person.
    case detailsAvatar
    /// The details composite of a group.
    case detailsComposite
    /// A details action circle.
    case detailsActionCircle
    /// The selected details tab pill.
    case detailsTabHeight
    /// A member grid avatar.
    case memberGridAvatar
    /// A grouped box row.
    case boxRowHeight
    /// A row of the full member list.
    case memberRow
    /// The room intro's avatar.
    case introAvatar
    /// A tapback badge circle.
    case tapbackBadge
    /// The tapback picker capsule's height.
    case pickerCapsule
    /// A circle of the tapback picker.
    case pickerCircle
    /// The picker's circle pitch.
    case pickerPitch
    /// The separate emoji circle beside the bubble.
    case pickerEmojiCircle
    /// The attribution panel's glyph circle.
    case attributionGlyphCircle
    /// A reactor avatar in the attribution panel.
    case attributionAvatar
    /// The unread dot.
    case unreadDot
    /// The smallest avatar badge.
    case avatarBadgeMinimum
    /// The ring around an avatar badge.
    case avatarBadgeRing
    /// A floating jump button.
    case floatingButton
    /// A poll option capsule.
    case pollOptionHeight
    /// Between poll options.
    case pollOptionGap
    /// The widest link card.
    case linkCardWidth
    /// The link card's footer.
    case linkCardFooter
    /// A file card.
    case fileCardHeight
    /// A file card's Quick Look thumbnail.
    case fileCardThumbnail
    /// The ink height of a sidebar symbol empty state's symbol.
    case unavailableSymbol
    /// The "To:" capsule of a new message.
    case toFieldHeight
    /// The "To:" capsule's plus circle.
    case toFieldPlus
    /// A call control.
    case callControl

    /// The token's value and whether it scales.
    package var definition: MetricDefinition {
        switch self {
        case .space2: .fixed(2)
        case .space4: .fixed(4)
        case .space6: .fixed(6)
        case .space8: .fixed(8)
        case .space12: .fixed(12)
        case .space16: .fixed(16)
        case .space20: .fixed(20)
        case .space24: .fixed(24)
        case .space32: .fixed(32)
        case .transcriptMargin: .fixed(20)
        case .bubbleInsetH: .scaled(12)
        case .bubbleInsetV: .scaled(8)
        case .tailDrop: .scaled(5.5)
        case .tailInset: .scaled(7)
        case .avatarToBubble: .fixed(7)
        case .runInnerGap: .scaled(3)
        case .runGap: .scaled(10)
        case .nameToBubble: .scaled(4)
        case .nameInset: .scaled(12)
        case .timeLineAbove: .scaled(18)
        case .timeLineBelow: .scaled(6)
        case .eventLinePitch: .scaled(16)
        case .headerToTimeLine: .fixed(18)
        case .statusAbove: .scaled(2)
        case .statusTrailingInset: .scaled(16)
        case .tapbackRise: .scaled(8)
        case .tapbackInset: .scaled(13)
        case .tapbackStep: .scaled(24)
        case .tapbackClearance: .scaled(26)
        case .composerMargin: .fixed(11)
        case .composerGap: .fixed(10)
        case .sidebarInset: .fixed(8)
        case .pinnedTop: .fixed(18.5)
        case .pinnedBottom: .fixed(21)
        case .pinnedNameGap: .fixed(9.5)
        case .rowAvatarLeading: .fixed(28)
        case .rowTextLeading: .fixed(74)
        case .rowTrailing: .fixed(22)
        case .rowSelectionInset: .fixed(10)
        case .unreadCentreX: .fixed(19)
        case .panelInset: .fixed(18)
        case .boxGap: .fixed(16)
        case .memberGap: .fixed(25.5)
        case .actionGap: .fixed(16)
        case .formWidth: .fixed(600)
        case .emptyTitleToBody: .fixed(23)
        case .bubbleRadius: .scaled(16)
        case .glassFieldRadius: .fixed(16)
        case .draftPreviewRadius: .fixed(12)
        case .cardRadius: .fixed(16)
        case .boxRadius: .fixed(12)
        case .pinTileRadius: .fixed(10)
        case .attributionRadius: .fixed(24)
        case .selfViewRadius: .fixed(12)
        case .codeRadius: .fixed(6)
        case .contentCardRadius: .fixed(12)
        case .sidebarWidth: .fixed(320)
        case .sidebarWidthMinimum: .fixed(220)
        case .sidebarWidthMaximum: .fixed(420)
        case .sidebarWidthNarrow: .fixed(96)
        case .contentMinimum: .fixed(400)
        case .inspectorWidth: .fixed(300)
        case .inspectorWidthMinimum: .fixed(280)
        case .inspectorWidthMaximum: .fixed(380)
        case .toolbarRow: .fixed(52)
        case .toolbarButton: .fixed(36)
        case .searchFieldHeight: .fixed(36)
        case .composerCircle: .fixed(30)
        case .composerFieldHeight: .fixed(32)
        case .composerFieldMaximum: .fixed(300)
        case .rowHeight: .fixed(86)
        case .rowHeightCompact: .fixed(52)
        case .rowAvatar: .fixed(40)
        case .rowAvatarCompact: .fixed(32)
        case .narrowRowHeight: .fixed(86)
        case .groupRowHeight: .fixed(28)
        case .pinnedAvatar: .fixed(72)
        case .pinnedPitch: .fixed(104)
        case .transcriptAvatar: .fixed(28)
        case .titleChipAvatar: .fixed(40)
        case .titleChipCapsule: .fixed(29)
        case .titleChipComposite: .fixed(40)
        case .detailsAvatar: .fixed(60)
        case .detailsComposite: .fixed(50)
        case .detailsActionCircle: .fixed(36)
        case .detailsTabHeight: .fixed(28)
        case .memberGridAvatar: .fixed(70)
        case .boxRowHeight: .fixed(47)
        case .memberRow: .fixed(44)
        case .introAvatar: .fixed(64)
        case .tapbackBadge: .fixed(28)
        case .pickerCapsule: .fixed(44)
        case .pickerCircle: .fixed(36)
        case .pickerPitch: .fixed(38)
        case .pickerEmojiCircle: .fixed(32)
        case .attributionGlyphCircle: .fixed(50)
        case .attributionAvatar: .fixed(32)
        case .unreadDot: .fixed(10)
        case .avatarBadgeMinimum: .fixed(12)
        case .avatarBadgeRing: .fixed(2)
        case .floatingButton: .fixed(32)
        case .pollOptionHeight: .fixed(32)
        case .pollOptionGap: .fixed(14)
        case .linkCardWidth: .fixed(348)
        case .linkCardFooter: .fixed(41)
        case .fileCardHeight: .fixed(89)
        case .fileCardThumbnail: .fixed(59)
        case .unavailableSymbol: .fixed(51)
        case .toFieldHeight: .fixed(36)
        case .toFieldPlus: .fixed(22)
        case .callControl: .fixed(44)
        }
    }
}

/// A one-number token's value at the default scale and whether it scales.
nonisolated package struct MetricDefinition: Sendable, Hashable {
    /// The value at `TranscriptScale.standard`.
    package let base: CGFloat
    /// Whether the value follows the transcript scale.
    package let scaling: MetricScaling

    /// A token that keeps its value at every scale.
    package static func fixed(_ value: CGFloat) -> MetricDefinition {
        MetricDefinition(base: value, scaling: .fixed)
    }

    /// A token marked "× s".
    package static func scaled(_ value: CGFloat) -> MetricDefinition {
        MetricDefinition(base: value, scaling: .transcript)
    }

    /// The value at `scale`.
    package func value(at scale: TranscriptScale) -> CGFloat {
        scaling.apply(base, scale: scale)
    }
}

/// The two-number tokens of DESIGN.md 2.5.
nonisolated package enum SizeToken: String, CaseIterable, Sendable {
    /// The window's default size.
    case windowDefault
    /// The window's minimum size.
    case windowMinimum
    /// The selected pinned tile.
    case pinnedTile
    /// An image preview in the composer.
    case draftPreview
    /// The tapback attribution panel.
    case attributionPanel
    /// The call window's self view.
    case callSelfView

    /// The size.
    package var size: CGSize {
        switch self {
        case .windowDefault: CGSize(width: 1100, height: 720)
        case .windowMinimum: CGSize(width: 760, height: 480)
        case .pinnedTile: CGSize(width: 93, height: 113)
        case .draftPreview: CGSize(width: 176, height: 124)
        case .attributionPanel: CGSize(width: 128, height: 128)
        case .callSelfView: CGSize(width: 200, height: 125)
        }
    }
}

/// The metrics of DESIGN.md 2.3 to 2.5, and the rules built on them.
///
/// ```swift
/// let inset = FabricMetric[.bubbleInsetH, scale]           // 12 × s
/// let maximum = FabricMetric.maxBubbleWidth(transcriptWidth: 900)
/// ```
nonisolated package enum FabricMetric {
    /// A token at the default scale.
    package static subscript(_ token: MetricToken) -> CGFloat {
        token.definition.base
    }

    /// A token at `scale`.
    package static subscript(_ token: MetricToken, scale scale: TranscriptScale) -> CGFloat {
        token.definition.value(at: scale)
    }

    /// A two-number token.
    package static subscript(_ token: SizeToken) -> CGSize {
        token.size
    }

    /// The widest a bubble may be in a transcript of `transcriptWidth` points: 0.6 of it, with no smaller absolute cap
    /// [M 10b].
    package static func maxBubbleWidth(transcriptWidth: CGFloat) -> CGFloat {
        max(0, transcriptWidth * maxBubbleShare)
    }

    /// The share of the transcript's width a bubble may take.
    package static let maxBubbleShare: CGFloat = 0.6

    /// A bubble's corner radius: `min(16 × s, height / 2)`, so a one-line bubble is a capsule.
    package static func bubbleRadius(height: CGFloat, scale: TranscriptScale) -> CGFloat {
        min(self[.bubbleRadius, scale: scale], max(0, height) / 2)
    }

    /// The width of a media bubble: `min(maxBubbleWidth, 300 × s)` [M 26a].
    package static func mediaBubbleWidth(maxBubbleWidth: CGFloat, scale: TranscriptScale) -> CGFloat {
        min(maxBubbleWidth, mediaBubbleBaseWidth * scale.factor)
    }

    /// A media bubble's width at the default scale.
    package static let mediaBubbleBaseWidth: CGFloat = 300

    /// The height of a media bubble from the media's aspect (height over width), clamped to 120 to 360 × s.
    package static func mediaBubbleHeight(width: CGFloat, aspect: CGFloat, scale: TranscriptScale) -> CGFloat {
        let lowest = mediaBubbleHeightRange.lowerBound * scale.factor
        let highest = mediaBubbleHeightRange.upperBound * scale.factor
        return min(highest, max(lowest, width * max(0, aspect)))
    }

    /// The heights a media bubble may take at the default scale.
    package static let mediaBubbleHeightRange: ClosedRange<CGFloat> = 120...360

    /// A link card's width: `min(maxBubbleWidth, 348)`.
    package static func linkCardWidth(maxBubbleWidth: CGFloat) -> CGFloat {
        min(maxBubbleWidth, self[.linkCardWidth])
    }

    /// An avatar badge's diameter: 40 percent of the avatar, at least 12.
    package static func avatarBadgeDiameter(avatar diameter: CGFloat) -> CGFloat {
        max(self[.avatarBadgeMinimum], diameter * avatarBadgeShare)
    }

    /// An avatar badge's diameter as a share of the avatar's.
    package static let avatarBadgeShare: CGFloat = 0.4

    /// The composer field's height for `lines` lines of text whose line height is `lineHeight`: 32 for one line,
    /// growing by the line height up to eight lines.
    package static func composerFieldHeight(lines: Int, lineHeight: CGFloat) -> CGFloat {
        let shown = min(max(lines, 1), composerFieldMaximumLines)
        return self[.composerFieldHeight] + CGFloat(shown &- 1) * lineHeight
    }

    /// The most lines the composer field grows to before it scrolls.
    package static let composerFieldMaximumLines = 8

    /// The most pinned tiles; further favourites list as rows with `pin.fill` (`pinnedMax`).
    package static let pinnedMaximum = 9

    /// A content card's widest size (C20).
    package static let contentCardMaximumWidth: CGFloat = 520
}
