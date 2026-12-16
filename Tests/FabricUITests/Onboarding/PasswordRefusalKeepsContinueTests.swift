import AppKit
import FabricComponents
import FabricPresentation
import FabricTestViews
import Testing

@testable import FabricUI

/// A wrong password's red line takes the room the password field keeps for it, so Continue and Forgot Password? stay
/// where they were (B-74): the line arrives, nothing under it moves.
@MainActor
struct PasswordRefusalKeepsContinueTests {
    /// The sign-in page before and after a wrong password draws Continue and Forgot Password? at the same place, and
    /// the refusal is drawn under the password field.
    @Test func aWrongPasswordMovesNothingUnderIt() throws {
        // Arrange
        let before = SetupPages.page(for: .choosing(SetupPagesTests.everyMethod(), nil), context: SetupPagesTests.named)
        let after = SetupPages.page(for: .choosing(SetupPagesTests.everyMethod(), .wrongCredentials), context: SetupPagesTests.named)

        // Act
        let first = try Self.places(of: before)
        let refused = try Self.places(of: after)

        // Assert
        #expect(!first.refusalShown)
        #expect(refused.refusalShown)
        #expect(refused.primary == first.primary, "Continue moved from \(first.primary) to \(refused.primary)")
        #expect(refused.forgot == first.forgot, "Forgot Password? moved from \(first.forgot) to \(refused.forgot)")
    }

    /// Where `page` draws Continue and Forgot Password? in its window, and whether it draws a refusal line.
    static func places(of page: SetupPage) throws -> (primary: CGRect, forgot: CGRect, refusalShown: Bool) {
        let view = SetupPageView(page: page, appIcon: nil, options: .fixed(.standard))
        let window = SetupFlowHarness.window(showing: view)
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        let views = TestViews.descendants(of: view)
        let primary = try #require(views.compactMap { $0 as? SetupPrimaryButton }.first)
        let forgot = try #require(views.compactMap { $0 as? ContentLinkButton }.first { $0.title == SetupCopy.forgotPassword })
        let refusal = views.contains { $0 is InlineNoticeView && !$0.isHidden }
        return (primary.convert(primary.bounds, to: nil), forgot.convert(forgot.bounds, to: nil), refusal)
    }
}
