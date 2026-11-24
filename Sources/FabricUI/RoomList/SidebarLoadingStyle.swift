internal import AppKit
package import FabricComponents

/// Uses the compact sidebar roles in the loading state before and after an account is mounted.
extension SidebarLoadingRows {
    /// The native startup title and status use the same role palette as the live header and list footer.
    package convenience init(listSize: ListSize, label: String, title: String? = nil, earlyStatus: String? = nil) {
        let avatar = FabricMetric.listRowAvatar(listSize)
        let columns = MetricToken.listGlyphColumn.numbers
        let glyphX = columns[0] + (columns[1] - columns[0] - avatar) / 2
        let titleText = title.map { name in
            NSAttributedString(string: name, attributes: FabricFont.attributes(.listScopeName).merging([
                .foregroundColor: FabricColor.color(.theme(.listTextUnread)),
            ]) { _, ink in ink })
        }
        let status = earlyStatus.map { message in
            NSAttributedString(string: message, attributes: FabricFont.attributes(.listEmptyLine).merging([
                .foregroundColor: FabricColor.color(.theme(.listMeta)),
            ]) { _, ink in ink })
        }
        self.init(pitch: RoomListDensity.compact.rowHeight(listSize), glyphX: glyphX, blockSide: avatar,
                  nameX: columns[1] + FabricMetric[.space8], label: label, title: titleText, status: status) { appearance in
            FabricColor.resolved(.listSkeleton, in: DesignAppearance(appearance)).color
        }
    }
}
