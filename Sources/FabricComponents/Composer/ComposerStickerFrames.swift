package import AppKit

/// The C57 picker keeps its header, grid and footer within the pane's available dimensions.
nonisolated package struct ComposerStickerFrames {
    /// The pack tab's image.
    package static let tabAvatar: CGFloat = 20
    /// The band for the editable search field.
    package static let searchHeight: CGFloat = 40
    /// The title and pack metadata band.
    package static let headerHeight: CGFloat = 44
    /// The pack header's image.
    package static let headerAvatar: CGFloat = 28
    /// The short block below the grid.
    package static let footerHeight: CGFloat = 32
    /// The disclosure trigger's height with one line of ink.
    package static let encryptionLineHeight: CGFloat = 28
    /// The pack picture's corners.
    package static let avatarRadius: CGFloat = 6
    /// A pack tab's smaller picture has tighter corners.
    package static let tabAvatarRadius: CGFloat = 4

    /// The search field inside its containing face.
    package let search: CGRect
    /// The visible outline of the search field.
    package let searchBox: CGRect
    /// The hairline underneath the tabs.
    package let stripRule: CGRect
    /// The pack header's picture.
    package let avatar: CGRect
    /// The pack header's primary line.
    package let title: CGRect
    /// The pack's origin and count.
    package let source: CGRect
    /// The results viewport.
    package let grid: CGRect
    /// The empty results state title.
    package let emptyTitle: CGRect
    /// The empty results state's optional help.
    package let emptyDetail: CGRect
    /// The current sticker's preview caption.
    package let footer: CGRect
    /// The line separating the results from the footer.
    package let footerRule: CGRect
    /// The line above the privacy statement.
    package let encryptionRule: CGRect
    /// The disclosure control.
    package let disclosure: CGRect
    /// The explanation's viewport.
    package let explanation: CGRect
    /// The explanation's entire scrollable document.
    package let document: CGRect

    /// Centres the native retry action on the empty description's line.
    package func retry(in size: CGSize) -> CGRect {
        CGRect(x: emptyDetail.midX - size.width / 2, y: emptyDetail.minY, width: size.width, height: size.height)
    }

    /// Fits the current header and privacy state alongside a scrollable grid.
    package init(size: CGSize, hasAvatar: Bool, hasSource: Bool, disclosureHeight: CGFloat, detailHeight: CGFloat, detailOpen: Bool) {
        let width = size.width
        let strip = ComposerPackTabs.pitch
        let inset = ComposerPackTabs.inset
        let rule = ComposerFieldMetrics.edge
        let textWidth = max(width - 2 * inset, 0)
        stripRule = CGRect(x: 0, y: strip - rule, width: width, height: rule)
        searchBox = CGRect(x: inset, y: strip + 6, width: textWidth, height: Self.searchHeight - 12)
        search = CGRect(x: 8, y: (searchBox.height - 18) / 2, width: max(searchBox.width - 16, 0), height: 18)

        let headerTop = strip + Self.searchHeight
        let side = Self.headerAvatar
        let textStart = inset + (hasAvatar ? side + 8 : 0)
        let headerTextWidth = max(width - textStart - inset, 0)
        avatar = CGRect(x: inset, y: headerTop + (Self.headerHeight - side) / 2, width: side, height: side)
        title = CGRect(x: textStart, y: headerTop + (hasSource ? 5 : 13), width: headerTextWidth, height: hasSource ? 17 : 18)
        source = CGRect(x: textStart, y: headerTop + 23, width: headerTextWidth, height: 16)

        let disclosureTop = headerTop + Self.headerHeight
        let contentHeight = max(size.height - disclosureTop - disclosureHeight, 0)
        let desiredDetails = detailHeight + ComposerStickerMetrics.anchorGap
        let cell = ComposerStickerMetrics.cell
        let canKeepFooter = !detailOpen || contentHeight >= Self.footerHeight + cell + min(desiredDetails, cell)
        let remaining = max(contentHeight - (canKeepFooter ? Self.footerHeight : 0), 0)
        let details = detailOpen
            ? ComposerStickerPlacement.disclosureHeight(available: remaining, desired: desiredDetails)
            : 0
        let gridHeight = remaining - details
        let gridTop = disclosureTop + disclosureHeight + details
        grid = CGRect(x: inset - 4, y: gridTop, width: textWidth + 8, height: gridHeight)
        emptyTitle = CGRect(x: inset, y: gridTop + 40, width: textWidth, height: 18)
        emptyDetail = CGRect(x: 2 * inset, y: gridTop + 62, width: max(width - 4 * inset, 0), height: 34)

        let footerTop = gridTop + gridHeight
        footerRule = canKeepFooter ? CGRect(x: 0, y: footerTop, width: width, height: rule) : .zero
        footer = canKeepFooter ? CGRect(x: inset, y: footerTop + 8, width: textWidth, height: 16) : .zero
        encryptionRule = CGRect(x: 0, y: disclosureTop, width: width, height: rule)
        disclosure = CGRect(x: inset, y: disclosureTop + rule, width: textWidth, height: max(disclosureHeight - rule, 0))
        explanation = CGRect(x: inset, y: disclosureTop + disclosureHeight, width: textWidth, height: details)
        document = CGRect(x: 0, y: 0, width: textWidth, height: detailHeight)
    }
}
