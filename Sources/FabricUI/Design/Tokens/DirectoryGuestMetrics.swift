internal import AppKit

/// The directory's guest state (DESIGN 3.16.1): Create Account… under the sentence that says why the directory is
/// hidden.
nonisolated enum DirectoryGuestMetrics {
    /// Create Account…'s height, an outlined button.
    static let createAccountHeight: CGFloat = 28
    /// The space between the sentence and Create Account….
    static let createAccountGap: CGFloat = 12
}
