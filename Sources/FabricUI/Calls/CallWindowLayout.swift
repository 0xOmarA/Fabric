package import AppKit

/// The call window's two sizes, as Slack's huddle has its large window and its mini window (`huddles/013`,
/// `huddles/037`): the large window opens for a call with video, the small one for a voice call, and the title's
/// trailing button switches between them for the rest of the call.
nonisolated package enum CallWindowSize: Sendable, Equatable {
    /// Slack's large huddle window: 960 x 600 pt the first time, resizable.
    case large
    /// Slack's mini window: 388 x 270 pt, not resizable.
    case small
}

/// Where the call window places its parts, computed from the window's size as a pure function (DESIGN.md 3.25.4).
///
/// Frames are in the window's content coordinates with the origin at the bottom left, as AppKit lays out an unflipped
/// view. The large window is Slack's large huddle window measured at its own scale (`huddles/013` is a 1x capture: its
/// traffic lights are 12 px): a 36 pt title band and a 60 pt control band of 47 pt rounded squares, 9 pt apart (a 56 pt
/// pitch), 4 pt above the window's bottom and centred on the window, the split controls 77 pt wide with their divider
/// 42 pt in, Leave 16 pt from the trailing edge, and between the bands the stage with equal square tiles side by side,
/// 18 pt apart, two thirds of the stage high. The small window is Slack's mini window (`huddles/037`, a 2x
/// capture): the title on a 30 pt band, the stage 2 pt in from the sides with 78 pt tiles 8 pt apart, and a centred row
/// of 48 pt circles 8 pt apart with Leave, 80 x 45 pt, 14 pt above the bottom.
///
/// ```swift
/// let layout = CallWindowLayout(size: bounds.size, window: .large, controls: [77, 77, 47, 47], leave: 74, bands: true)
/// leave.frame = layout.leave
/// ```
nonisolated package struct CallWindowLayout: Sendable, Equatable {
    /// The large window's first size.
    package static let videoSize = CGSize(width: 960, height: 600)
    /// The small window's size.
    package static let audioSize = CGSize(width: 388, height: 270)
    /// The large window's smallest size.
    package static let videoMinimum = CGSize(width: 480, height: 300)
    /// The large window's title band.
    package static let titleBand: CGFloat = 36
    /// The small window's title band.
    package static let smallTitleBand: CGFloat = 30
    /// The large window's control band.
    package static let controlBand: CGFloat = 60
    /// A large window control's side: Slack's 47 pt rounded square (`huddles/013`: y 846 to 892).
    package static let control: CGFloat = 47
    /// A large window control's corner radius.
    package static let controlRadius: CGFloat = 8
    /// A split control's width: Slack's microphone and camera splits are 77 pt (`huddles/013`: x 514 to 590).
    package static let splitControl: CGFloat = 77
    /// A split control's main segment, before its divider: Slack's divider stands 42 pt in (`huddles/013`: x 556).
    package static let splitMain: CGFloat = 42
    /// The space between the large window's controls: Slack's squares stand on a 56 pt pitch.
    package static let controlGap: CGFloat = 9
    /// The large window's row above its bottom edge: Slack's squares end 4 pt above the window's foot.
    package static let rowBottom: CGFloat = 4
    /// The distance of Leave from the large window's trailing edge, and the space kept between the controls and Leave.
    package static let edge: CGFloat = 16
    /// A small window control's side: Slack's 48 pt circle.
    package static let smallControl: CGFloat = 48
    /// The space between the small window's controls, and before Leave.
    package static let smallGap: CGFloat = 8
    /// The small window's Leave.
    package static let smallLeave = CGSize(width: 80, height: 45)
    /// The small window's row above its bottom edge.
    package static let smallRowBottom: CGFloat = 14
    /// The space between the small window's stage and its row.
    package static let smallStageGap: CGFloat = 10
    /// The small window's stage inset from the sides.
    package static let stageInset: CGFloat = 2
    /// The space between the large window's tiles.
    package static let tileGap: CGFloat = 18
    /// The space between the small window's tiles.
    package static let smallTileGap: CGFloat = 8
    /// The small window's tile.
    package static let smallTile: CGFloat = 78
    /// The large tiles' share of the stage's height.
    package static let tileShare: CGFloat = 0.66
    /// The large tiles' least margin to the stage's sides.
    package static let tileMargin: CGFloat = 24
    /// A large tile's corner radius.
    package static let tileRadius: CGFloat = 10
    /// A small tile's corner radius.
    package static let smallTileRadius: CGFloat = 6
    /// The least side of a tile that draws its name pill.
    package static let pillTile: CGFloat = 120
    /// The name pill's height.
    package static let pillHeight: CGFloat = 30
    /// The name pill's inset from the tile's bottom leading corner.
    package static let pillInset: CGFloat = 10
    /// The inset of the status pill from the stage's top leading corner.
    package static let statusInset: CGFloat = 10
    /// The small tile of a screen share: the peer's camera beside its screen, this side's camera and share preview.
    package static let tileSize = CGSize(width: 200, height: 125)
    /// The space between stacked small tiles.
    package static let stackGap: CGFloat = 8
    /// The ended window's avatar.
    package static let avatar: CGFloat = 64
    /// The ended window's buttons: 32 pt tall, 8 pt apart.
    package static let endedHeight: CGFloat = 32
    /// The space between the ended window's buttons.
    package static let endedGap: CGFloat = 8

    /// The title band; zero while it is hidden.
    package let titleBand: CGRect
    /// The control band; zero in the small window and while it is hidden.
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
            let total = widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * Self.controlGap
            let leaveX = size.width - Self.edge - leaveWidth
            let start = min(((size.width - total) / 2).rounded(), leaveX - Self.edge - total)
            controls = bands ? Self.row(widths, from: start, y: rowY, height: Self.control, gap: Self.controlGap) : []
            leave = bands ? CGRect(x: leaveX, y: rowY, width: leaveWidth, height: Self.control) : .zero
            titleCentreY = size.height - titleCentre
        case .small:
            let rowTop = Self.smallRowBottom + Self.smallControl
            titleBand = CGRect(x: 0, y: size.height - Self.smallTitleBand, width: size.width, height: Self.smallTitleBand)
            controlBand = .zero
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

    /// The frames of `count` equal square tiles side by side, centred in `stage`: the small window's 78 pt tiles, or
    /// the large window's, two thirds of the stage high and narrow enough to keep 24 pt from its sides.
    package static func tiles(count: Int, in stage: CGRect, window: CallWindowSize) -> [CGRect] {
        guard count > 0 else {
            return []
        }
        let gap = window == .large ? tileGap : smallTileGap
        let gaps = CGFloat(count - 1) * gap
        let side: CGFloat
        switch window {
        case .large:
            side = max(0, min((stage.width - 2 * tileMargin - gaps) / CGFloat(count), stage.height * tileShare).rounded(.down))
        case .small:
            side = max(0, min(smallTile, (stage.width - 16 - gaps) / CGFloat(count), stage.height - 16).rounded(.down))
        }
        let total = side * CGFloat(count) + gaps
        let x = (stage.midX - total / 2).rounded()
        let y = (stage.midY - side / 2).rounded()
        return (0..<count).map { CGRect(x: x + CGFloat($0) * (side + gap), y: y, width: side, height: side) }
    }

    /// The small tiles of a screen share stacked upward from the stage's bottom leading corner, 16 pt in, 8 pt apart.
    package static func stackedTiles(count: Int, in stage: CGRect) -> [CGRect] {
        (0..<count).map { index in
            CGRect(x: stage.minX + edge, y: stage.minY + edge + CGFloat(index) * (tileSize.height + stackGap), width: tileSize.width, height: tileSize.height)
        }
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
