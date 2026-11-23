package import AppKit
package import FabricComponents

/// The measured C64 link action for Clear Filters, the sort and Show More.
package final class SearchPageLink: SearchResultLinkButton {
    /// Supplies C64's link typography, ink and mark to the native result action.
    package init() {
        super.init(
            metrics: .init(height: SearchPageMetrics.metaLine, disclosureGap: SearchPageMetrics.chipMenuGap, disclosureWidth: SearchPageMetrics.chipTrailingSide),
            font: { FabricFont.font(size: $0, weight: .semibold, design: .standard) },
            ink: { FabricColor.resolved(.link, in: DesignAppearance($0)).color },
            marker: { FabricSymbol.image(SymbolUse(.chevronDown, SearchPageMetrics.chipTrailingSide, .semibold), hierarchicalColour: $0) })
    }

    /// The page provides the action's styling.
    package required init?(coder: NSCoder) { nil }
}
