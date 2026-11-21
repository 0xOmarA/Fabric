package import AppKit

/// DESIGN 3.25.4 to 3.25.6 window and preview measurements.
nonisolated package enum CallWindowMetrics {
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
    /// A small window control's side: Slack's mini window's 40 pt rounded square (`huddles/031`: y 308 to 348).
    package static let smallControl: CGFloat = 40
    /// A small window split's width: Slack's mini microphone and camera splits are 64 pt (`huddles/031`: x 1118 to 1182).
    package static let smallSplitControl: CGFloat = 64
    /// A small window split's main segment, before its divider (`huddles/031`: the divider 35 pt in).
    package static let smallSplitMain: CGFloat = 35
    /// The space between the small window's controls, and before Leave.
    package static let smallGap: CGFloat = 8
    /// The small window's Leave (`huddles/031`: 80 x 40 pt, radius 8).
    package static let smallLeave = CGSize(width: 80, height: 40)
    /// The small window's row above its bottom edge (`huddles/031`: 8 pt).
    package static let smallRowBottom: CGFloat = 8
    /// The space between the small window's stage and its row (`huddles/031`: 11 pt).
    package static let smallStageGap: CGFloat = 11
    /// The small window's stage inset from the sides (`huddles/031`: 8 pt).
    package static let stageInset: CGFloat = 8
    /// The space between the large window's tiles.
    package static let tileGap: CGFloat = 18
    /// The space between the small window's tiles.
    package static let smallTileGap: CGFloat = 8
    /// The small window's tile.
    package static let smallTile: CGFloat = 78
    /// The large tiles' share of the stage's height.
    package static let tileShare: CGFloat = 0.66
    /// The large stage's top row, which the status pill sits in and the tiles are centred below (`huddles/013`: 40 pt).
    package static let tileTopRow: CGFloat = 40
    /// The large tiles' least margin to the stage's sides.
    package static let tileMargin: CGFloat = 24
    /// A large tile's corner radius.
    package static let tileRadius: CGFloat = 10
    /// A small tile's corner radius.
    package static let smallTileRadius: CGFloat = 6
    /// The least side of a tile that draws its name pill.
    package static let pillTile: CGFloat = 120
    /// The name pill's height (`huddles/013`: 32.5 pt).
    package static let pillHeight: CGFloat = 32.5
    /// The name pill's inset from the tile's bottom leading corner (`huddles/013`: 9 pt).
    package static let pillInset: CGFloat = 9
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

    /// Only the expanded video stage can trade its idle toolbar for more picture.
    package static func hidesIdleChrome(isExpanded: Bool, displaysVideo: Bool) -> Bool {
        isExpanded && displaysVideo
    }

    /// Centers the whole video toolbar when Leave cannot sit separately beside centered controls.
    package static func videoToolbar(
        in width: CGFloat, controls widths: [CGFloat], leave leaveWidth: CGFloat
    ) -> (controls: CGFloat, leave: CGFloat) {
        let controlsWidth = widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * controlGap
        let centeredControls = ((width - controlsWidth) / 2).rounded()
        let trailingLeave = width - edge - leaveWidth
        if centeredControls + controlsWidth + edge <= trailingLeave {
            return (centeredControls, trailingLeave)
        }
        let groupStart = ((width - controlsWidth - edge - leaveWidth) / 2).rounded()
        return (groupStart, groupStart + controlsWidth + edge)
    }

    /// The small tiles of a screen share stacked upward from the stage's bottom leading corner, 16 pt in, 8 pt apart.
    package static func stackedTiles(count: Int, in stage: CGRect) -> [CGRect] {
        guard count > 0 else { return [] }
        let aspect = tileSize.width / tileSize.height
        let heightBudget = (stage.height - 2 * edge - CGFloat(count - 1) * stackGap) / CGFloat(count)
        let widthBudget = (stage.width - 2 * edge) / aspect
        let height = max(0, min(tileSize.height, heightBudget, widthBudget))
        return (0..<count).map { index in
            CGRect(x: stage.minX + edge, y: stage.minY + edge + CGFloat(index) * (height + stackGap), width: height * aspect, height: height)
        }
    }
}
