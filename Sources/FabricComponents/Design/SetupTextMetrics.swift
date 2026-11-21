package import AppKit

/// The native text-measurement coordinates for sign-in labels and fields.
nonisolated package enum SetupTextMetrics {
    /// Ordinary setup body copy occupies up to three lines.
    package static let bodyLineLimit = 3
    /// The test rectangle for reading the native cell's drawing inset.
    package static let probeRect = CGRect(x: 0, y: 0, width: 100, height: 100)
    /// AppKit's line-fragment inset for the setup page's text.
    package static let lineFragmentPadding: CGFloat = 2
    /// The sign-in input and main action point size.
    package static let fieldPointSize: CGFloat = 18
    /// The standard helper, link and step-body point size.
    package static let helpPointSize: CGFloat = 15
    /// The kicker, error and weather caption point size.
    package static let captionPointSize: CGFloat = 13
    /// The capitalized divider word.
    package static let dividerPointSize: CGFloat = 16
    /// The monospaced device grant code.
    package static let grantPointSize: CGFloat = 28
    /// The line for ordinary status text and step copy.
    package static let helpLineHeight: CGFloat = 22
    /// The line for captions under controls.
    package static let captionLineHeight: CGFloat = 18
    /// The line of the sign-in lead.
    package static let bodyLineHeight: CGFloat = 26
    /// Minimum title size at narrow widths and maximum number of visible title lines.
    package static let minimumTitleSize: CGFloat = 16
    /// The longest measured title spans two lines.
    package static let titleLineLimit = 2
    /// Tracking between the digits of the device code.
    package static let grantTracking: CGFloat = 2
}
