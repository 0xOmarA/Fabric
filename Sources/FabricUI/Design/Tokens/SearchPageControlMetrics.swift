internal import QuartzCore

/// Results page control geometry from DESIGN.md §3.6.8.6 and C67.
nonisolated enum SearchPageControlMetrics {
    /// The empty and retry action's edge, inside its layer.
    static let outline: CGFloat = 1
    /// The space between the search empty hint and its action in DESIGN §3.6.8.6.
    static let emptyActionGap: CGFloat = 12
    /// The outlined older-message action fills the result column in DESIGN §3.6.4.
    static let serverActionHeight: CGFloat = 34
    /// The action's rounded edge.
    static let serverActionRadius: CGFloat = 9
    /// The action's magnifier.
    static let serverGlyphSide: CGFloat = 12.5
    /// The progress indicator that replaces the outlined action during its request.
    static let serverProgressSide: CGFloat = 16
    /// The air around the centered server footnote.
    static let serverFootnoteGap: CGFloat = 7
}
