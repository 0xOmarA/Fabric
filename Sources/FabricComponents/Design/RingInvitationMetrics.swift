package import AppKit

/// The measured incoming-call invitation card from DESIGN 3.25.3.
nonisolated package enum RingInvitationMetrics {
    /// Outer card geometry.
    package static let size = CGSize(width: 244, height: 124)
    /// Card corner radius.
    package static let radius: CGFloat = 8
    /// Leading and top card inset.
    static let padding: CGFloat = 12
    /// Caller portrait size.
    package static let avatarSide: CGFloat = 20
    /// Optical offset of the portrait within the text inset.
    static let avatarOffset: CGFloat = 2
    /// Separation after the inline portrait.
    static let avatarGap: CGFloat = 6
    /// Invitation type size.
    package static let typeSize: CGFloat = 15
    /// Maximum number of lines in the invitation.
    static let lineCount = 2
    /// Height of a response button.
    static let buttonHeight: CGFloat = 34
    /// Minimum width of a response button.
    static let buttonWidth: CGFloat = 72
    /// Bottom and trailing response inset.
    static let buttonInset: CGFloat = 16
    /// Space between responses.
    static let buttonGap: CGFloat = 8
}
