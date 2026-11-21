package import AppKit

/// Call text, marks and insets shared by the mini and large windows.
nonisolated package enum CallVisualMetrics {
    /// The large title's type size.
    package static let titleLarge: CGFloat = 15
    /// The mini title's type size.
    package static let titleSmall: CGFloat = 13
    /// How much smaller the headphones are than the title's type.
    static let titleGlyphDifference: CGFloat = 2
    /// Space above and below the large split divider.
    static let splitLargeInset: CGFloat = 12
    /// Space above and below the mini split divider.
    static let splitSmallInset: CGFloat = 10
    /// Draws the split hairline at a point.
    static let splitDividerWidth: CGFloat = 1
    /// Splits use a translucent copy of their current ink.
    static let splitDividerOpacity: CGFloat = 0.25
    /// A disabled on plate blends halfway into the stage.
    static let disabledPlateBlend: CGFloat = 0.5
    /// Symbol sizes in the large and mini controls.
    static let largeControlGlyph: CGFloat = 18
    /// Symbol size in a mini control.
    static let smallControlGlyph: CGFloat = 16
    /// Width of the large share glyph.
    static let largeShareGlyph: CGFloat = 20
    /// Width of the mini share glyph.
    static let smallShareGlyph: CGFloat = 18
    /// Point size of the device menu chevron.
    package static let deviceChevronGlyph: CGFloat = 11
    /// The headphones need one extra point to align with the other icons.
    package static let headphonesGlyphExpansion: CGFloat = 1
    /// Name capsule type size.
    package static let namePillType: CGFloat = 14
    /// The standalone identity line beneath a compact call portrait.
    package static let compactIdentityHeight: CGFloat = 24
    /// Space at either end of a participant's name pill.
    static let namePillPadding: CGFloat = 12
    /// Muted microphone glyph size.
    package static let muteGlyph: CGFloat = 12
    /// Space between the mute glyph and its name.
    static let muteGlyphGap: CGFloat = 6
    /// Thin outline on a small call preview.
    static let previewEdge: CGFloat = 0.5
    /// Height of the share caption's pill.
    static let shareCaptionHeight: CGFloat = 20
    /// The top inset of the share caption.
    static let shareCaptionInset: CGFloat = 6
    /// Horizontal padding in the share caption.
    static let shareCaptionPadding: CGFloat = 8
    /// Insets for the held notification's label within the stage.
    package static let heldInset: CGFloat = 12
    /// The held label can wrap onto a second line.
    static let heldLineCount = 2
    /// The Gaussian radius over the last frame of a held screen.
    static let heldBlurRadius: CGFloat = 24
    /// The clearance below a camera-off portrait for a hold caption.
    static let heldPortraitGap: CGFloat = 8
    /// The call-ended reason's top gap below its avatar.
    static let endedReasonGap: CGFloat = 10
    /// Horizontal margins of the call-ended reason.
    static let endedReasonInset: CGFloat = 16
    /// Wrap long call-ended instructions through three lines.
    static let endedReasonLines = 3
    /// Chrome that stays at full opacity while another region fades.
    package static let fullyVisibleOpacity: CGFloat = 1
    /// The centered title's line and overlay space.
    package static let titleHeight: CGFloat = 22
    /// The shared reservation for traffic lights and size controls around the title.
    package static let titleControlClearance: CGFloat = 160
    /// Minimum width of a text action in the detached window.
    package static let minimumActionWidth: CGFloat = 72
    /// Native size control side and trailing center at either window size.
    package static let sizeButtonSide: CGFloat = 28
    /// Large size control center from the trailing edge.
    package static let largeSizeCentre: CGFloat = 32
    /// Mini size control center from the trailing edge.
    package static let smallSizeCentre: CGFloat = 31
    /// The mini title aligns to the traffic lights' capitals.
    package static let miniTitleLift: CGFloat = 1.5
    /// The mini size control's vertical correction.
    package static let miniSizeLift: CGFloat = 2
    /// Window title fallback if AppKit reports no title bar.
    package static let fallbackTitleCentre: CGFloat = 16
    /// Mini window's inset from the default screen edges.
    package static let miniWindowInset: CGFloat = 16
    /// The visible area used when placement supplies no display.
    package static let fallbackVisibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
    /// Detached status and ended copy.
    package static let statusType: CGFloat = 12
    /// The held label over the stage.
    package static let heldType: CGFloat = 22
    /// The keypad's tabular digits.
    package static let keypadType: CGFloat = 22
    /// Name above the ended status and dock title.
    package static let prominentTitleType: CGFloat = 17
}
