package import SwiftUI

/// C67's measured sizes for a verification subject.
nonisolated package enum VerificationContentMetrics {
    /// The square occupied by the shared portrait or device tile.
    package static let pictureSide: CGFloat = 36
    /// The symbol centred on the device tile.
    package static let deviceGlyphSide: CGFloat = 17
}

/// C67's subject row: the same arrangement for an account portrait and an own-device glyph.
package struct VerificationSubjectRow<Picture: View, Name: View, Identifier: View>: View {
    /// The picture of this account or device.
    private let picture: Picture
    /// The display name.
    private let name: Name
    /// The Matrix ID or device ID, absent while a broadcast request has no responding device.
    private let identifier: Identifier

    /// Arranges the supplied display facts; the caller resolves fonts and picture demand for its account.
    package init(@ViewBuilder picture: () -> Picture, @ViewBuilder name: () -> Name, @ViewBuilder identifier: () -> Identifier) {
        self.picture = picture()
        self.name = name()
        self.identifier = identifier()
    }

    /// The picture and identity in reading order.
    package var body: some View {
        HStack(spacing: 12) {
            picture.frame(width: VerificationContentMetrics.pictureSide, height: VerificationContentMetrics.pictureSide)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                name
                identifier
            }
        }
    }
}

/// The 36 pt neutral C67 tile when verification is of another own device.
package struct VerificationDeviceTile<Icon: View>: View {
    /// The appearance's glyph tile fill.
    private let fill: Color
    /// The device-specific symbol.
    private let icon: Icon

    /// Fits a caller-supplied device symbol to the tile.
    package init(fill: Color, @ViewBuilder icon: () -> Icon) {
        self.fill = fill
        self.icon = icon()
    }

    /// The neutral tile with its decorative glyph.
    package var body: some View {
        icon.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(fill, in: RoundedRectangle(cornerRadius: 8))
    }
}
