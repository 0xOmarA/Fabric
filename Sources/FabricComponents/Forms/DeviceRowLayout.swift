package import SwiftUI

/// The anatomy of a Devices tab row (DESIGN.md 3.14.13 and 3.24.3).
nonisolated package enum DeviceRowMetrics {
    /// A device row uses the Settings security row height.
    package static var height: CGFloat { SettingsRowPlate.Variant.securityHeight }
    /// Device text starts this far into the card.
    package static let separatorInset: CGFloat = 56
    /// The square tile behind the device glyph.
    package static let tileSide: CGFloat = 32
    /// The tile's corner radius.
    package static let tileRadius: CGFloat = 8
    /// The size of the device glyph.
    package static let glyphSize: CGFloat = 17
    /// The size of the verification seal.
    package static let sealSize: CGFloat = 13
    /// The device name's text size.
    package static let nameSize: CGFloat = 14
    /// The last-seen line's text size.
    package static let detailSize: CGFloat = 13
    /// A cold device read occupies two row slots in the same card.
    package static let loadingRows = ["first-device-loading", "second-device-loading"]
    /// The in-card refusal fits its text and one retry.
    package static let failedMinimumHeight: CGFloat = 64
    /// Tints the selected device tile without losing the selected glyph.
    package static let selectedTileOpacity = 0.18
    /// Keeps the selected detail distinct from the selected name.
    package static let selectedDetailOpacity = 0.85
    /// The gap between the device tile, labels and trailing seal.
    fileprivate static let gap: CGFloat = 12
    /// The gap between the name and last-seen line.
    fileprivate static let lineGap: CGFloat = 1
    /// Keeps the seal away from long labels.
    fileprivate static let spacerMinimum: CGFloat = 8
}

/// The visible device information, with a verification seal only when the caller supplies one.
package struct DeviceRowLayout<Tile: View, Name: View, Detail: View, Seal: View>: View {
    /// The colored device tile.
    private let tile: Tile
    /// The displayed name.
    private let name: Name
    /// The device detail or last-seen line.
    private let detail: Detail
    /// The verification mark, when the device was verified.
    private let seal: Seal?

    /// Measures and arranges this device's visible information.
    package init(tile: Tile, name: Name, detail: Detail, seal: Seal?) {
        self.tile = tile
        self.name = name
        self.detail = detail
        self.seal = seal
    }

    /// The tile and name stay leading, and the seal stays at the trailing edge.
    package var body: some View {
        HStack(spacing: DeviceRowMetrics.gap) {
            tile
            VStack(alignment: .leading, spacing: DeviceRowMetrics.lineGap) {
                name
                detail
            }
            Spacer(minLength: DeviceRowMetrics.spacerMinimum)
            if let seal {
                seal
            }
        }
    }
}


/// Holds the space of one Device row on the first read, using the same tile and text slots as loaded rows.
package struct DeviceLoadingRow: View {
    /// The placeholder ink for the current appearance.
    let fill: Color

    /// A placeholder for one device.
    package init(fill: Color) { self.fill = fill }

    /// A tile and two bars in the device card's ordinary layout.
    package var body: some View {
        DeviceRowLayout(
            tile: RoundedRectangle(cornerRadius: DeviceRowMetrics.tileRadius, style: .continuous)
                .fill(fill).frame(width: DeviceRowMetrics.tileSide, height: DeviceRowMetrics.tileSide),
            name: Capsule().fill(fill).frame(width: 140, height: 10),
            detail: Capsule().fill(fill).frame(width: 90, height: 8),
            seal: Optional<EmptyView>.none
        )
        .frame(minHeight: DeviceRowMetrics.height)
        .accessibilityHidden(true)
    }
}
