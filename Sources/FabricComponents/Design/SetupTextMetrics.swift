package import AppKit

/// The native text-measurement coordinates for sign-in labels and fields.
nonisolated package enum SetupTextMetrics {
    /// Ordinary setup body copy occupies up to three lines.
    package static let bodyLineLimit = 3
    /// The test rectangle for reading the native cell's drawing inset.
    package static let probeRect = CGRect(x: 0, y: 0, width: 100, height: 100)
    /// AppKit's line-fragment inset for the setup page's text.
    package static let lineFragmentPadding: CGFloat = 2
}
