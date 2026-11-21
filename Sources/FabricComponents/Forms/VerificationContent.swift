package import SwiftUI

/// C67's measured sizes for a verification subject and its waiting sentence.
nonisolated package enum VerificationContentMetrics {
    /// The square occupied by the shared portrait or device tile.
    package static let pictureSide: CGFloat = 36
    /// The side of the progress sign in a status line.
    package static let indicatorSide: CGFloat = 14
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

/// A verification sentence, with the shared busy sign where the person is waiting for another device.
package struct VerificationStatusLine<Indicator: View, Sentence: View>: View {
    /// Whether this step is waiting.
    private let busy: Bool
    /// The application's shared progress renderer.
    private let indicator: Indicator
    /// The sentence that explains the step.
    private let sentence: Sentence

    /// Supplies the progress sign and sentence.
    package init(busy: Bool, @ViewBuilder indicator: () -> Indicator, @ViewBuilder sentence: () -> Sentence) {
        self.busy = busy
        self.indicator = indicator()
        self.sentence = sentence()
    }

    /// Keeps the progress sign with its sentence and out of the accessibility reading order.
    package var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if busy {
                indicator.frame(width: VerificationContentMetrics.indicatorSide, height: VerificationContentMetrics.indicatorSide)
                    .accessibilityHidden(true)
            }
            sentence.fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The show and scan placements in C67. The caller supplies the shared QR generator or live camera.
package struct VerificationQRPlacement<Content: View>: View {
    /// Which side of the verification is shown.
    nonisolated package enum Mode: Sendable {
        /// A black-on-white QR code the other device reads.
        case code
        /// The receiving camera with a rounded viewport.
        case camera
    }

    /// The image or camera.
    private let content: Content
    /// The placement above.
    private let mode: Mode
    /// The QR card's hairline.
    private let edge: Color

    /// A centred show or scan placement.
    package init(_ mode: Mode, edge: Color, @ViewBuilder content: () -> Content) {
        self.mode = mode
        self.edge = edge
        self.content = content()
    }

    /// The white QR card and the masked camera view have their own measured footprints.
    package var body: some View {
        Group {
            switch mode {
            case .code:
                content.frame(width: 200, height: 200)
                    .padding(16)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(edge, lineWidth: 1) }
            case .camera:
                content.frame(width: 320, height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .frame(maxWidth: .infinity)
    }
}
