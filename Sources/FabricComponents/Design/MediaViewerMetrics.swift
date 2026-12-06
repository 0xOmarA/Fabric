package import AppKit

/// C71's measured viewer geometry, type sizes and loading motion.
nonisolated package enum MediaViewerMetrics {
    /// Space occupied by the controls in the video transport.
    package static let playbackButtonWidth: CGFloat = 32
    package static let volumeGlyphWidth: CGFloat = 20
    package static let scrubberGap: CGFloat = 6
    package static let sliderCornerRadius: CGFloat = 5

    /// Header height below the toolbar band.
    package static let headerHeight: CGFloat = 56
    /// Header, arrows and zoom capsule inset from the viewport edge.
    package static let inset: CGFloat = 16
    /// Reserved space on each side of the picture.
    package static let sideRoom: CGFloat = 72
    /// Reserved space below the picture.
    package static let footRoom: CGFloat = 60
    /// Sender portrait side.
    package static let avatarSide: CGFloat = 36
    /// Portrait-to-text gap.
    static let avatarGap: CGFloat = 8
    /// Header title line height.
    static let titleLine: CGFloat = 22.5
    /// Header subtitle line height.
    static let subtitleLine: CGFloat = 15
    /// Side of a toolbar glyph.
    static let toolGlyph: CGFloat = 20
    /// Side of a toolbar button.
    package static let toolSide: CGFloat = 36
    /// The panel's inset from the window's sides and bottom.
    package static let panelInset: CGFloat = 28
    /// The panel's corner radius.
    static let panelRadius: CGFloat = 8
    /// How far the blurred backing reaches past the panel.
    static let backingBleed: CGFloat = 100
    /// The pixel size the backing is shrunk to, which blurs it when drawn large.
    static let backingPixels = CGSize(width: 8, height: 6)
    /// Height of the header and footer bands the picture stays clear of.
    package static let band: CGFloat = 85
    /// The portrait's inset from the panel's top-leading corner.
    static let headerInset: CGFloat = 12
    /// Close's inset from the panel's top-trailing corner.
    static let closeInset: CGFloat = 8
    /// The title's top inside the panel.
    static let titleTop: CGFloat = 12
    /// The trailing tools' inset from the panel's trailing edge.
    static let toolTrailing: CGFloat = 12
    /// Between neighbouring tools.
    static let toolGap: CGFloat = 12
    /// Height of the zoom group.
    static let zoomHeight: CGFloat = 32
    /// The zoom group's inset from the panel's bottom.
    static let zoomBottom: CGFloat = 10
    /// Width of a zoom step button.
    static let zoomStepWidth: CGFloat = 35
    /// Width of the zoom slider.
    static let sliderWidth: CGFloat = 54
    /// The zoom group's corner radius.
    static let zoomRadius: CGFloat = 6
    /// Between the zoom group and Fit.
    static let fitGap: CGFloat = 9
    /// Subtitle offset below the center of the header.
    static let lineOffset: CGFloat = 1
    /// Side of a header or zoom control.
    package static let controlSide: CGFloat = 28
    /// Side of a paging arrow.
    package static let arrowSide: CGFloat = 36
    /// Separation between the action capsule and More.
    static let actionGap: CGFloat = 8
    /// Inner spacing at either end of the zoom capsule.
    static let zoomInset: CGFloat = 4
    /// Title and failure heading size.
    package static let primaryType: CGFloat = 15
    /// Subtitle and failure reason size.
    package static let secondaryType: CGFloat = 13
    /// The header's second line's size, as Slack's.
    package static let subtitleType: CGFloat = 12
    /// The side of the hash or lock before the conversation's name in the second line.
    static let placeGlyph: CGFloat = 12
    /// The space between that glyph and the name.
    static let placeGap: CGFloat = 2
    /// The extra space Slack keeps after the name.
    static let placeTrail: CGFloat = 4
    /// Small glass control glyph size.
    static let controlGlyph: CGFloat = 15
    /// Paging arrow glyph size.
    static let arrowGlyph: CGFloat = 17
    /// Side of the animation replay control.
    static let playSide: CGFloat = 24
    /// Inset of Play from the picture's trailing and bottom edges.
    static let playInset: CGFloat = 6
    /// Play glyph size.
    static let playGlyph: CGFloat = 11
    /// How much denser the Play circle's dim fill gets under the pointer (B-93).
    static let playHoverStep: CGFloat = 0.15
    /// How much denser the Play circle's dim fill gets while it is held (B-93).
    static let playPressedStep: CGFloat = 0.3
    /// Side of the spinner and width of the warning glyph.
    static let spinnerSide: CGFloat = 32
    /// Thickness of the progress bar on the viewer's backdrop.
    package static let barHeight: CGFloat = 3
    /// Standard bar measure.
    static let loadingBarWidth: CGFloat = 120
    /// Separation between the loading bar and its caption.
    static let loadingLabelGap: CGFloat = 8
    /// Fraction of the track occupied by the indeterminate segment.
    static let progressSegment: CGFloat = 0.25
    /// Seconds per indeterminate progress sweep.
    static let progressDuration: Double = 1.2
    /// Maximum explanation width.
    static let failureMeasure: CGFloat = 420
    /// Failure symbol size and frame height.
    static let failureGlyph: CGFloat = 28
    /// Gap after the failure symbol.
    static let failureTitleGap: CGFloat = 10
    /// Gap after the failure title.
    static let failureReasonGap: CGFloat = 4
    /// Space between the last line and Try Again.
    static let retryGap: CGFloat = 14
    /// Minimum fitting width of the Retry capsule.
    static let retryMinWidth: CGFloat = 96
    /// Additional fitting width for the native glass bezel.
    static let retryHorizontalPadding: CGFloat = 24
    /// Edge width when Reduce Transparency replaces glass.
    package static let opaqueGlassEdge: CGFloat = 1
    /// Keeps both failure text roles above 4.5:1 even over a pure white preview.
    package static let failureVeilOpacity: CGFloat = 0.76
    /// The beginning of a surface reveal.
    package static let invisibleOpacity: CGFloat = 0
    /// The end of a surface reveal.
    package static let visibleOpacity: CGFloat = 1
    /// Strengthens the backing when Increase Contrast is active.
    static let increasedFailureVeilOpacity: CGFloat = 0.82
    /// Keyboard pan distance in points.
    package static let keyboardPan: CGFloat = 40
    /// Offset from a viewer button to its native menu.
    package static let menuGap: CGFloat = 4
}
