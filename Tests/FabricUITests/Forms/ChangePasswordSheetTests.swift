import AppKit
import FabricAccount
import FabricCore
import FabricPresentation
import FabricUI
import SwiftUI
import Testing

/// The Change Password sheet (3.24.2) as AppKit hosts it.
@MainActor
@Suite
struct ChangePasswordSheetTests {
    /// Current Password is a password field and New and Verify are new passwords, so the system's password features
    /// offer a strong password for the last two and fill only the first (3.24.2, `.textContentType(.newPassword)`).
    @Test func newAndVerifyAreNewPasswordFields() throws {
        // Arrange
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let facts = AccountFormFacts(
            account: account, server: "example.org", displayName: "Noor", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
            password: .change, signOut: true, createAccount: false, signOutAll: false, deactivate: false)
        let host = NSHostingView(rootView: ChangePasswordSheet(model: AccountFormModel(facts: facts) { _ in }))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host

        // Act
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let fields = Self.descendants(of: host).compactMap { $0 as? NSSecureTextField }
            .sorted { Self.top(of: $0, in: host) < Self.top(of: $1, in: host) }
        let types = fields.map(\.contentType)
        window.close()

        // Assert
        #expect(types == [.password, .newPassword, .newPassword], "\(types)")
    }

    /// How far `view`'s top is from `root`'s top.
    static func top(of view: NSView, in root: NSView) -> CGFloat {
        let frame = root.convert(view.bounds, from: view)
        return root.isFlipped ? frame.minY : root.bounds.height - frame.maxY
    }

    /// Every view under `root`, depth first.
    static func descendants(of root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
