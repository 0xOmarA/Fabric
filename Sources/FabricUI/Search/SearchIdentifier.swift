package import AppKit

/// The identifiers the search surfaces name their views with, which the design harness reads as regions and parts.
nonisolated package enum SearchIdentifier {
    /// The results card's surface.
    package static let resultsCardSurface = NSUserInterfaceItemIdentifier("fabric.design.card fabric.part.search-results")
    /// The results card's content.
    package static let resultsCard = NSUserInterfaceItemIdentifier("fabric.part.search-results-list")
    /// The suggestions panel's content.
    package static let suggestions = NSUserInterfaceItemIdentifier("fabric.part.search-suggestions")
}
