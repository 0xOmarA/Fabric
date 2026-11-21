internal import AppKit
internal import FabricComponents

/// Supplies the shared date pill with the transcript's measured design tokens.
enum TimelineDatePill {
    /// The date divider as measured in DESIGN SM41 and drawn in the transcript.
    static let metrics = DatePillMetrics(dividerHeight: FabricMetric[.dateDivider], pillHeight: MetricToken.dateDivider.numbers[1])

    /// A passive date pill using the shared font, symbol and colours of the transcript.
    static func makeView() -> DatePillView {
        DatePillView(
            metrics: metrics,
            font: FabricFont.font(.datePill),
            chevron: FabricSymbol.image(SymbolUse(.chevronDown, DatePillMetrics.chevronSide, .semibold))
        ) { appearance in
            let shadow = CardShadow.shadows(in: DesignAppearance(appearance)).first.map {
                DatePillShadow(offset: CGSize(width: 0, height: -$0.offsetY), blur: $0.blur, colour: $0.colour.color)
            }
            return DatePillPalette(
                ink: FabricColor.color(.bodyText), fill: FabricColor.color(.cardBackground),
                edge: FabricColor.color(.hairline), shadow: shadow)
        }
    }
}
