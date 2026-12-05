package import AppKit
package import SwiftUI

/// Geometry shared by the Devices pane and the security review.
nonisolated package enum DeviceListMetrics {
    /// The standard list's row height and selection insets come from the shared plate.
    package static let rowHeight = SettingsRowPlate.Variant.securityHeight
    /// The tile's side.
    package static let tileSide: CGFloat = 32
    /// The device glyph's size.
    package static let glyphSize: CGFloat = 17
    /// The seal's size.
    package static let sealSize: CGFloat = 13
    /// The name's point size.
    package static let nameSize: CGFloat = 14
    /// The detail's point size.
    package static let detailSize: CGFloat = 13
    /// The column's leading and trailing insets.
    static let rowInset: CGFloat = 12
    /// The gap between the tile and text.
    static let labelGap: CGFloat = 12
    /// Dividers line up with the text.
    package static let separatorInset = rowInset + tileSide + labelGap
    /// Corners for the plate surrounding the list.
    static let cardRadius: CGFloat = 12
    /// Corners for the device tile.
    static let tileRadius: CGFloat = 8
    /// The line inside the card and between devices.
    static let edgeWidth: CGFloat = 1
    /// Space between the two lines of a device's name and detail.
    static let textGap: CGFloat = 1
    /// Spacer ahead of the trailing verification seal.
    static let sealGap: CGFloat = 8
    /// The size of the compact list when the read failed.
    static let failureHeight: CGFloat = 64
    /// Distance between the card and its actions.
    package static let actionGap: CGFloat = 8
    /// The second line of actions sits slightly lower.
    package static let utilityInset: CGFloat = 4
    /// Height of the skeleton bars.
    static let longBar = CGSize(width: 140, height: 10)
    /// Size of the shorter detail bar.
    static let shortBar = CGSize(width: 90, height: 8)
    /// Vertical gap between skeleton bars.
    static let skeletonGap: CGFloat = 6
}

/// The device card keeps the same row measure and border in Settings and Security.
package struct DeviceListFrame<Content: View>: View {
    /// The card's resolved fill and edge roles.
    private let fill: Color
    /// The card and divider ink.
    private let border: Color
    /// The ready rows, refusal or skeleton placements.
    private let content: Content

    /// Fits the current content under one outline.
    package init(fill: Color, border: Color, @ViewBuilder content: () -> Content) {
        self.fill = fill
        self.border = border
        self.content = content()
    }

    /// The widest the content runs.
    @Environment(\.formMeasure) private var formMeasure

    /// Keeps the entire content stack and its border at the same width.
    package var body: some View {
        let corners = RoundedRectangle(cornerRadius: DeviceListMetrics.cardRadius, style: .continuous)
        VStack(spacing: 0) {
            content
        }
        .frame(maxWidth: formMeasure)
        .background(fill)
        .clipShape(corners)
        .overlay(corners.strokeBorder(border, lineWidth: DeviceListMetrics.edgeWidth).allowsHitTesting(false))
    }

    /// Divides two adjacent devices unless the selection plate meets the line.
    package static func separator(_ ink: Color, bySelection: Bool = false) -> some View {
        Rectangle().fill(ink)
            .frame(height: DeviceListMetrics.edgeWidth)
            .padding(.leading, DeviceListMetrics.separatorInset)
            .opacity(bySelection ? 0 : 1)
            .accessibilityHidden(true)
    }

    /// Fits the loading tile and two bars in the same footprint as a listed device.
    package static func skeleton(_ ink: Color) -> some View {
        HStack(spacing: DeviceListMetrics.labelGap) {
            RoundedRectangle(cornerRadius: DeviceListMetrics.tileRadius, style: .continuous)
                .fill(ink).frame(width: DeviceListMetrics.tileSide, height: DeviceListMetrics.tileSide)
            VStack(alignment: .leading, spacing: DeviceListMetrics.skeletonGap) {
                Capsule().fill(ink).frame(width: DeviceListMetrics.longBar.width, height: DeviceListMetrics.longBar.height)
                Capsule().fill(ink).frame(width: DeviceListMetrics.shortBar.width, height: DeviceListMetrics.shortBar.height)
            }
            Spacer()
        }
        .padding(.horizontal, DeviceListMetrics.rowInset)
        .frame(height: DeviceListMetrics.rowHeight)
        .accessibilityHidden(true)
    }

    /// Gives a refusal the same minimum card height in either placement, its words at the card's leading edge (the
    /// caller insets them as a row's tile) and a row inset above and below them, so neither the line nor its button
    /// meets the card's edge (C-25: the words were centred as a block and touched the top).
    package static func refusal<Words: View>(@ViewBuilder words: () -> Words) -> some View {
        words()
            .padding(.vertical, DeviceListMetrics.rowInset)
            .frame(maxWidth: .infinity, minHeight: DeviceListMetrics.failureHeight, alignment: .leading)
    }
}

/// One device's identity and optional verified seal in the 52 pt settings row.
package struct SecurityDeviceLabel: View {
    /// A set of inks for the current selection state.
    package struct Ink {
        /// The device name's ink.
        let name: Color
        /// The secondary details' ink.
        let detail: Color
        /// The fill behind the device's symbol.
        let tile: Color
        /// The trusted device's seal.
        let seal: Color

        /// Supplies the displayed row roles.
        package init(name: Color, detail: Color, tile: Color, seal: Color) {
            self.name = name
            self.detail = detail
            self.tile = tile
            self.seal = seal
        }
    }

    /// The visible device name.
    private let name: String
    /// The device ID, last-seen time, or current-device label.
    private let detail: String
    /// The appropriate device symbol.
    private let glyph: NSImage?
    /// The verified mark. Absent for an unverified device.
    private let seal: NSImage?
    /// Helps identify the seal visually with the pointer.
    private let verifiedHelp: String
    /// The fonts of the two lines.
    private let nameFont: Font
    /// The detail's font.
    private let detailFont: Font
    /// States share the same positions and change the label and icon inks together.
    private let ink: Ink

    /// Supplies the device's display data and roles.
    package init(
        name: String, detail: String, glyph: NSImage?, seal: NSImage?, verifiedHelp: String,
        nameFont: Font, detailFont: Font, ink: Ink
    ) {
        self.name = name
        self.detail = detail
        self.glyph = glyph
        self.seal = seal
        self.verifiedHelp = verifiedHelp
        self.nameFont = nameFont
        self.detailFont = detailFont
        self.ink = ink
    }

    /// The selected secondary line uses a quieter version of the same ink.
    package static func selectedDetail(_ ink: Color) -> Color { ink.opacity(0.85) }

    /// Tints the selected device tile with the selection's own foreground.
    package static func selectedTile(_ ink: Color) -> Color { ink.opacity(0.18) }

    /// The same device label owns the tile, typography and seal on both cards.
    package var body: some View {
        HStack(spacing: DeviceListMetrics.labelGap) {
            RoundedRectangle(cornerRadius: DeviceListMetrics.tileRadius, style: .continuous)
                .fill(ink.tile)
                .frame(width: DeviceListMetrics.tileSide, height: DeviceListMetrics.tileSide)
                .overlay {
                    if let glyph { Image(nsImage: glyph).accessibilityHidden(true) }
                }
            VStack(alignment: .leading, spacing: DeviceListMetrics.textGap) {
                Text(name).font(nameFont).foregroundStyle(ink.name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(detailFont).foregroundStyle(ink.detail).lineLimit(1)
            }
            Spacer(minLength: DeviceListMetrics.sealGap)
            if let seal {
                Image(nsImage: seal).renderingMode(.template).foregroundStyle(ink.seal)
                    .accessibilityHidden(true).help(verifiedHelp)
            }
        }
        .padding(.horizontal, DeviceListMetrics.rowInset)
        .frame(height: DeviceListMetrics.rowHeight)
    }
}
