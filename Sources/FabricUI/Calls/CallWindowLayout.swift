package import AppKit

/// Where the call window places its parts, computed from the window's size as a pure function (DESIGN.md 3.25.4).
///
/// Frames are in the window's content coordinates with the origin at the bottom left, as AppKit lays out an unflipped
/// view. The video window centres its circles on the window with End 16 pt from the trailing edge, sliding the circles
/// leading where they would come closer than 16 pt to End; the audio window centres the whole row with End 16 pt after
/// more; both put the row's bottom 16 pt above the window's bottom. `callControlRowKeepsOrderAndEndTrailing` reads these
/// frames back at 480, 960 and 1440 pt.
///
/// ```swift
/// let layout = CallWindowLayout(size: bounds.size, layout: .video, circles: 4, titleCentre: 16)
/// endCapsule.frame = layout.end
/// ```
nonisolated package struct CallWindowLayout: Sendable, Equatable {
    /// The window's sizes the first time (3.25.4): the video window and the audio window.
    package static let videoSize = CGSize(width: 960, height: 600)
    /// The audio window's fixed size.
    package static let audioSize = CGSize(width: 360, height: 300)
    /// The video window's smallest size.
    package static let videoMinimum = CGSize(width: 480, height: 300)
    /// A circle's side.
    package static let circle: CGFloat = 44
    /// The space between circles.
    package static let circleGap: CGFloat = 12
    /// End's size: an 84 x 44 pt capsule.
    package static let endSize = CGSize(width: 84, height: 44)
    /// The edge distance of End, of the row's bottom and the space kept between the circles and End.
    package static let edge: CGFloat = 16
    /// The stage insets for tiles: 16 pt leading and trailing, 52 pt from the top, 76 pt from the bottom.
    package static let tileInsets = (leading: CGFloat(16), trailing: CGFloat(16), top: CGFloat(52), bottom: CGFloat(76))
    /// A tile's size (2.5 `callSelfView`).
    package static let tileSize = CGSize(width: 200, height: 125)
    /// The space between stacked tiles.
    package static let tileGap: CGFloat = 8
    /// The bottom scrim's height.
    package static let bottomScrim: CGFloat = 120
    /// The top scrim's height.
    package static let topScrim: CGFloat = 64
    /// The large avatar's side.
    package static let avatar: CGFloat = 96
    /// The audio window's avatar top, below the window's top.
    package static let audioAvatarTop: CGFloat = 40
    /// The space between the avatar and the name, and between the avatar and a status or held label under it.
    package static let avatarGap: CGFloat = 12
    /// The space between the name and the status line.
    package static let nameGap: CGFloat = 4
    /// The ended window's capsules: 36 pt tall, 12 pt apart.
    package static let endedHeight: CGFloat = 36
    /// The space between the ended window's capsules.
    package static let endedGap: CGFloat = 12

    /// The circles' frames, leading to trailing.
    package let circles: [CGRect]
    /// End's frame; zero once the call has ended.
    package let end: CGRect
    /// The avatar's frame in the audio and ended windows and in the video window's waiting and camera-off states.
    package let avatar: CGRect
    /// The centre line of the name capsule, the traffic lights' centre line.
    package let titleCentreY: CGFloat

    /// The layout of a window of `size` showing `layout` with `circles` circles before End; `titleCentre` is the
    /// distance from the window's top to the traffic lights' centre line.
    package init(size: CGSize, layout: CallLayout, circles count: Int, titleCentre: CGFloat) {
        let rowY = Self.edge
        let groupWidth = count > 0 ? CGFloat(count) * Self.circle + CGFloat(count - 1) * Self.circleGap : 0
        let start: CGFloat
        switch layout {
        case .video:
            let endX = size.width - Self.edge - Self.endSize.width
            let centred = ((size.width - groupWidth) / 2).rounded()
            start = min(centred, endX - Self.edge - groupWidth)
            end = CGRect(x: endX, y: rowY, width: Self.endSize.width, height: Self.endSize.height)
        case .audio:
            let total = groupWidth + (count > 0 ? Self.edge : 0) + Self.endSize.width
            start = ((size.width - total) / 2).rounded()
            end = CGRect(x: start + groupWidth + (count > 0 ? Self.edge : 0), y: rowY, width: Self.endSize.width, height: Self.endSize.height)
        case .ended:
            start = 0
            end = .zero
        }
        circles = (0..<(layout == .ended ? 0 : count)).map { index in
            CGRect(x: start + CGFloat(index) * (Self.circle + Self.circleGap), y: rowY, width: Self.circle, height: Self.circle)
        }
        let avatarX = ((size.width - Self.avatar) / 2).rounded()
        switch layout {
        case .audio:
            avatar = CGRect(x: avatarX, y: size.height - Self.audioAvatarTop - Self.avatar, width: Self.avatar, height: Self.avatar)
        case .video, .ended:
            avatar = Self.centredAvatar(in: size, x: avatarX)
        }
        titleCentreY = size.height - titleCentre
    }

    /// The avatar of a window larger than the audio window: the audio window's place where the window is that small,
    /// else centred a little above the window's middle, so the avatar, the name and the status read as one group
    /// over the row.
    private static func centredAvatar(in size: CGSize, x: CGFloat) -> CGRect {
        guard size.height > audioSize.height else {
            return CGRect(x: x, y: size.height - audioAvatarTop - avatar, width: avatar, height: avatar)
        }
        let groupCentre = (size.height + edge + endedHeight) / 2
        return CGRect(x: x, y: (groupCentre - avatar / 2 + 24).rounded(), width: avatar, height: avatar)
    }

    /// The video window's picture area: the window less Slack's title band (the traffic lights' line and as much again
    /// below it) and its control band (the row's 44 pt with 16 pt above and below), both drawn in `callStage`.
    package static func pictureArea(in size: CGSize, titleCentre: CGFloat) -> CGRect {
        let title = (titleCentre * 2).rounded()
        let band = circle + edge * 2
        return CGRect(x: 0, y: band, width: size.width, height: max(0, size.height - band - title))
    }

    /// The tiles stacked upward from the bottom leading corner of the stage insets, 8 pt apart, in the order given.
    package static func stackedTiles(count: Int, size: CGSize) -> [CGRect] {
        let tile = tileSize
        return (0..<count).map { index in
            CGRect(
                x: tileInsets.leading, y: tileInsets.bottom + CGFloat(index) * (tile.height + tileGap), width: tile.width, height: tile.height)
        }
    }

    /// The peer's camera tile at the top trailing corner of the stage insets.
    package static func peerTile(size: CGSize) -> CGRect {
        let tile = tileSize
        return CGRect(x: size.width - tileInsets.trailing - tile.width, y: size.height - tileInsets.top - tile.height, width: tile.width, height: tile.height)
    }

    /// The ended window's capsules of `widths`, centred 16 pt above the bottom, 12 pt apart.
    package static func endedActions(widths: [CGFloat], size: CGSize) -> [CGRect] {
        let total = widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * endedGap
        var x = ((size.width - total) / 2).rounded()
        return widths.map { width in
            defer { x += width + endedGap }
            return CGRect(x: x, y: edge, width: width, height: endedHeight)
        }
    }
}
