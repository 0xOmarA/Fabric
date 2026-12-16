package import QuartzCore

/// Layout values shared by different views.
nonisolated package enum FabricMetric {
    package static let windowDefault = CGSize(width: 1280, height: 800)
    package static let toolbarBand: CGFloat = 40
    package static let cardGutter: CGFloat = 4
    package static let cardRadius: CGFloat = 12
    package static let cardSharedInset: CGFloat = 0
    package static let rightCardWidth: CGFloat = 400
    package static let sheetPadding: CGFloat = 24

    package static let railWidth: CGFloat = 70
    package static let railTile: CGFloat = 36
    package static let railTileRadius: CGFloat = 8
    package static let railSpaceTile: CGFloat = 36
    package static let railSpaceTileRadius: CGFloat = 8
    package static let railSpaceTop: CGFloat = 6
    package static let railSpacePitch: CGFloat = 44
    package static let railSpaceFade: CGFloat = 12

    package static let listPaneRim: CGFloat = 1
    package static let listHeaderHeight: CGFloat = 50
    package static let listHeaderWithTopic: CGFloat = 66
    package static let listChevronCentre: CGFloat = 24
    package static let listSectionLabel: CGFloat = 40
    package static let listSectionGap: CGFloat = 10
    package static let listRowInset: CGFloat = 8
    package static let listGlyphLeading: CGFloat = 32
    package static let listGlyphTrailing: CGFloat = 48
    package static let listGlyphWidth = listGlyphTrailing - listGlyphLeading
    package static let listSuffixGap: CGFloat = 6
    package static let listTrailingGap: CGFloat = 4
    package static let listTrailingInset: CGFloat = 16
    package static let listEmptySymbol: CGFloat = 28

    package static let headerLeading: CGFloat = 18
    package static let headerTrailing: CGFloat = 12
    package static let headerCapsuleGap: CGFloat = 6
    package static let headerBadgeGap: CGFloat = 6
    package static let tabUnderline: CGFloat = 2
    package static let tabUnderlineRadius: CGFloat = 1

    package static let dateDividerHeight: CGFloat = 40
    package static let messageMargin: CGFloat = 20
    package static let avatarToText: CGFloat = 8
    package static let timeToContext: CGFloat = 8
    package static let contextToBadge: CGFloat = 6
    package static let hoverBarInset: CGFloat = 18
    package static let hoverBarRise: CGFloat = 16

    package static let skeletonBarHeight: CGFloat = 8
    package static let skeletonBarGap: CGFloat = 10
    package static let skeletonBarRadius: CGFloat = 4

    package static func isFloating(windowWidth: CGFloat, floatingAllowed: Bool) -> Bool {
        floatingAllowed && windowWidth >= 980
    }

    package static func cardGutter(windowWidth: CGFloat, floatingAllowed: Bool) -> CGFloat {
        isFloating(windowWidth: windowWidth, floatingAllowed: floatingAllowed) ? cardGutter : 0
    }
}
