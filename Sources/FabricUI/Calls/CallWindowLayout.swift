package import AppKit
internal import FabricComponents

/// The call window's two sizes, as Slack's huddle has its large window and its mini window (`huddles/013`,
/// `huddles/037`): the large window opens for a call with video, the small one for a voice call, and the title's
/// trailing button switches between them for the rest of the call.
nonisolated package enum CallWindowSize: Sendable, Equatable {
    /// Slack's large huddle window: 960 x 600 pt the first time, resizable.
    case large
    /// Slack's mini window: 388 x 270 pt, its one size; its zoom button shows the large window.
    case small
}

/// Where the call window places its parts, computed from the window's size as a pure function (DESIGN.md 3.25.4).
///
/// Frames are in the window's content coordinates with the origin at the bottom left, as AppKit lays out an unflipped
/// view. The large window is Slack's large huddle window measured at its own scale (`huddles/013` is a 1x capture: its
/// traffic lights are 12 px): a 36 pt title band and a 60 pt control band of 47 pt rounded squares, 9 pt apart (a 56 pt
/// pitch), 4 pt above the window's bottom and centred on the window, the split controls 77 pt wide with their divider
/// 42 pt in, and Leave 16 pt from the trailing edge when it fits beside the centred controls. Between the bands the
/// stage has equal square tiles side by side, 18 pt apart, two thirds of the stage high, centred below the stage's 40 pt top row (`huddles/013`: the tiles span y 193
/// to 720 of 897). The small window is Slack's current mini window (`huddles/031`, 2026, a 1x capture), whose row is the
/// large window's in small: the title on a 30 pt band, the stage 8 pt in from the sides with 78 pt tiles 8 pt apart,
/// and a centred row of 40 pt rounded squares 8 pt apart (the microphone and the camera 64 pt splits) with Leave, an
/// 80 x 40 pt rounded rectangle, 8 pt above the bottom and 11 pt under the stage.
///
/// ```swift
/// let layout = CallWindowLayout(size: bounds.size, window: .large, controls: [77, 77, 47, 47], leave: 74, titleCentre: 16, bands: true)
/// leave.frame = layout.leave
/// ```
nonisolated package struct CallWindowLayout: Sendable, Equatable {
    /// The large window's first size.
    package static let videoSize = CallWindowMetrics.videoSize
    /// The small window's size.
    package static let audioSize = CallWindowMetrics.audioSize
    /// The large window's smallest size.
    package static let videoMinimum = CallWindowMetrics.videoMinimum
    /// The large window's title band.
    package static let titleBand = CallWindowMetrics.titleBand
    package static let smallTitleBand = CallWindowMetrics.smallTitleBand
    /// The large window's control band.
    package static let controlBand = CallWindowMetrics.controlBand
    /// A large window control's side: Slack's 47 pt rounded square (`huddles/013`: y 846 to 892).
    package static let control = CallWindowMetrics.control
    /// A large window control's corner radius.
    package static let controlRadius = CallWindowMetrics.controlRadius
    /// A split control's width: Slack's microphone and camera splits are 77 pt (`huddles/013`: x 514 to 590).
    package static let splitControl = CallWindowMetrics.splitControl
    /// A split control's main segment, before its divider: Slack's divider stands 42 pt in (`huddles/013`: x 556).
    package static let splitMain = CallWindowMetrics.splitMain
    /// The space between the large window's controls: Slack's squares stand on a 56 pt pitch.
    package static let controlGap = CallWindowMetrics.controlGap
    /// The large window's row above its bottom edge: Slack's squares end 4 pt above the window's foot.
    package static let rowBottom = CallWindowMetrics.rowBottom
    /// The distance of Leave from the large window's trailing edge, and the space kept between the controls and Leave.
    package static let edge = CallWindowMetrics.edge
    /// A small window control's side: Slack's mini window's 40 pt rounded square (`huddles/031`: y 308 to 348).
    package static let smallControl = CallWindowMetrics.smallControl
    /// A small window split's width: Slack's mini microphone and camera splits are 64 pt (`huddles/031`: x 1118 to 1182).
    package static let smallSplitControl = CallWindowMetrics.smallSplitControl
    /// A small window split's main segment, before its divider (`huddles/031`: the divider 35 pt in).
    package static let smallSplitMain = CallWindowMetrics.smallSplitMain
    /// The space between the small window's controls, and before Leave.
    package static let smallGap = CallWindowMetrics.smallGap
    /// The small window's Leave (`huddles/031`: 80 x 40 pt, radius 8).
    package static let smallLeave = CallWindowMetrics.smallLeave
    /// The small window's row above its bottom edge (`huddles/031`: 8 pt).
    package static let smallRowBottom = CallWindowMetrics.smallRowBottom
    /// The space between the small window's stage and its row (`huddles/031`: 11 pt).
    package static let smallStageGap = CallWindowMetrics.smallStageGap
    /// The small window's stage inset from the sides (`huddles/031`: 8 pt).
    package static let stageInset = CallWindowMetrics.stageInset
    /// The space between the large window's tiles.
    package static let tileGap = CallWindowMetrics.tileGap
    /// The space between the small window's tiles.
    package static let smallTileGap = CallWindowMetrics.smallTileGap
    package static let smallTile = CallWindowMetrics.smallTile
    /// The large tiles' share of the stage's height.
    package static let tileShare = CallWindowMetrics.tileShare
    /// The large stage's top row, which the status pill sits in and the tiles are centred below (`huddles/013`: 40 pt).
    package static let tileTopRow = CallWindowMetrics.tileTopRow
    /// The large tiles' least margin to the stage's sides.
    package static let tileMargin = CallWindowMetrics.tileMargin
    /// A large tile's corner radius.
    package static let tileRadius = CallWindowMetrics.tileRadius
    /// A small tile's corner radius.
    package static let smallTileRadius = CallWindowMetrics.smallTileRadius
    /// The least side of a tile that draws its name pill.
    package static let pillTile = CallWindowMetrics.pillTile
    /// The name pill's height (`huddles/013`: 32.5 pt).
    package static let pillHeight = CallWindowMetrics.pillHeight
    /// The name pill's inset from the tile's bottom leading corner (`huddles/013`: 9 pt).
    package static let pillInset = CallWindowMetrics.pillInset
    /// The inset of the status pill from the stage's top leading corner.
    package static let statusInset = CallWindowMetrics.statusInset
    /// The small tile of a screen share: the peer's camera beside its screen, this side's camera and share preview.
    package static let tileSize = CallWindowMetrics.tileSize
    /// The space between stacked small tiles.
    package static let stackGap = CallWindowMetrics.stackGap
    /// The ended window's avatar.
    package static let avatar = CallWindowMetrics.avatar
    /// The ended window's buttons: 32 pt tall, 8 pt apart.
    package static let endedHeight = CallWindowMetrics.endedHeight
    /// The space between the ended window's buttons.
    package static let endedGap = CallWindowMetrics.endedGap

    /// The title band; zero while it is hidden.
    package let titleBand: CGRect
    /// The control band; zero while it is hidden. The small window's runs from its foot to its title band, under the stage
    /// panel.
    package let controlBand: CGRect
    /// The stage between the bands.
    package let stage: CGRect
    /// The controls' frames, leading to trailing; empty while the row is hidden.
    package let controls: [CGRect]
    /// Leave's frame; zero while the row is hidden.
    package let leave: CGRect
    /// The centre line of the title.
    package let titleCentreY: CGFloat

    /// The layout of a window of `size` in `window`'s size, its row holding controls of `widths` before Leave of
    /// `leaveWidth` (the small window's Leave is fixed), the title on `titleCentre` below the window's top (the traffic
    /// lights' line), the bands and the row shown while `bands` holds (the large window hides them with its controls).
    package init(size: CGSize, window: CallWindowSize, controls widths: [CGFloat], leave leaveWidth: CGFloat, titleCentre: CGFloat, bands: Bool) {
        switch window {
        case .large:
            let top = bands ? Self.titleBand : 0
            let bottom = bands ? Self.controlBand : 0
            titleBand = bands ? CGRect(x: 0, y: size.height - top, width: size.width, height: top) : .zero
            controlBand = bands ? CGRect(x: 0, y: 0, width: size.width, height: bottom) : .zero
            stage = CGRect(x: 0, y: bottom, width: size.width, height: max(0, size.height - top - bottom))
            let rowY = Self.rowBottom
            let toolbar = CallWindowMetrics.videoToolbar(in: size.width, controls: widths, leave: leaveWidth)
            controls = bands ? Self.row(widths, from: toolbar.controls, y: rowY, height: Self.control, gap: Self.controlGap) : []
            leave = bands ? CGRect(x: toolbar.leave, y: rowY, width: leaveWidth, height: Self.control) : .zero
            // Slack centres the large window's title and size glyph on its 36 pt band (`huddles/013`: the title's capitals
            // 13 to 24 pt, the glyph 9 to 26); with the band hidden a failure text takes the traffic lights' line.
            titleCentreY = bands ? size.height - Self.titleBand / 2 : size.height - titleCentre
        case .small:
            let rowTop = Self.smallRowBottom + Self.smallControl
            titleBand = CGRect(x: 0, y: size.height - Self.smallTitleBand, width: size.width, height: Self.smallTitleBand)
            // Slack's mini window runs the control band's gradient under its stage panel to the title band.
            controlBand = CGRect(x: 0, y: 0, width: size.width, height: max(0, size.height - Self.smallTitleBand))
            let stageY = rowTop + Self.smallStageGap
            stage = CGRect(
                x: Self.stageInset, y: stageY, width: max(0, size.width - 2 * Self.stageInset), height: max(0, size.height - Self.smallTitleBand - stageY))
            let total = widths.reduce(0, +) + CGFloat(widths.count) * Self.smallGap + Self.smallLeave.width
            let start = ((size.width - total) / 2).rounded()
            controls = Self.row(widths, from: start, y: Self.smallRowBottom, height: Self.smallControl, gap: Self.smallGap)
            let leaveX = start + widths.reduce(0, +) + CGFloat(widths.count) * Self.smallGap
            leave = CGRect(
                x: leaveX, y: Self.smallRowBottom + ((Self.smallControl - Self.smallLeave.height) / 2).rounded(), width: Self.smallLeave.width,
                height: Self.smallLeave.height)
            titleCentreY = size.height - min(titleCentre, Self.smallTitleBand / 2 + 1)
        }
    }

    /// Frames of `widths` laid leading to trailing from `x`, `gap` apart, at `y`.
    private static func row(_ widths: [CGFloat], from x: CGFloat, y: CGFloat, height: CGFloat, gap: CGFloat) -> [CGRect] {
        var next = x
        return widths.map { width in
            defer { next += width + gap }
            return CGRect(x: next, y: y, width: width, height: height)
        }
    }

    /// The side-by-side tiles in `stage`, including the compact audio identities when present. The large tiles occupy
    /// two thirds of the stage height and leave at least 24 pt at either side below its 40 pt top row.
    package static func tiles(count: Int, in stage: CGRect, window: CallWindowSize, compactNameWidth: CGFloat? = nil) -> [CGRect] {
        guard count > 0 else {
            return []
        }
        let gap = window == .large ? tileGap : smallTileGap
        let gaps = CGFloat(count - 1) * gap
        let side: CGFloat
        let identity = window == .small && compactNameWidth != nil ? CallVisualMetrics.compactIdentityHeight : 0
        let width: CGFloat
        switch window {
        case .large:
            side = max(0, min((stage.width - 2 * tileMargin - gaps) / CGFloat(count), stage.height * tileShare).rounded(.down))
            width = side
        case .small:
            let available = max(0, ((stage.width - 2 * stageInset - gaps) / CGFloat(count)).rounded(.down))
            side = max(0, min(smallTile, available, stage.height - 2 * stageInset - identity).rounded(.down))
            // Leave enough room below both portraits for the wider name without enlarging the pictures.
            width = min(available, max(side, ceil(compactNameWidth ?? 0)))
        }
        let total = width * CGFloat(count) + gaps
        let x = (stage.midX - total / 2).rounded()
        // The large window's tiles are centred below the stage's top row, the small window's on the stage.
        let centreY = window == .large ? stage.minY + max(0, stage.height - tileTopRow) / 2 : stage.midY
        let height = side + identity
        let y = (centreY - height / 2).rounded()
        return (0..<count).map { CGRect(x: x + CGFloat($0) * (width + gap), y: y, width: width, height: height) }
    }

    /// The shared stage takes the available height into account before arranging the previews.
    package static func stackedTiles(count: Int, in stage: CGRect) -> [CGRect] {
        CallWindowMetrics.stackedTiles(count: count, in: stage)
    }

    /// The peer's camera tile at the stage's top trailing corner, 16 pt in, during its screen share.
    package static func peerTile(in stage: CGRect) -> CGRect {
        CGRect(x: stage.maxX - edge - tileSize.width, y: stage.maxY - edge - tileSize.height, width: tileSize.width, height: tileSize.height)
    }

    /// The ended window's buttons of `widths`, centred on the small window's row line, 8 pt apart.
    package static func endedActions(widths: [CGFloat], size: CGSize) -> [CGRect] {
        let total = widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * endedGap
        var x = ((size.width - total) / 2).rounded()
        let y = smallRowBottom + ((smallControl - endedHeight) / 2).rounded()
        return widths.map { width in
            defer { x += width + endedGap }
            return CGRect(x: x, y: y, width: width, height: endedHeight)
        }
    }
}
