import AppKit
import FabricAccount
import FabricComponents
import FabricCore
import FabricPresentation
import FabricUI
import SwiftUI
import Testing

/// The Change Password sheet (3.24.2) as AppKit hosts it.
@MainActor
@Suite
struct ChangePasswordSheetTests {
    /// The password sheet takes the height of its fields or confirmation, even in a tall host.
    @Test func passwordSheetFitsItsContentInATallHost() throws {
        // Arrange
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@sender:example.org"), displayName: nil, access: .member)
        let facts = AccountFormFacts(
            account: account, server: "example.org", displayName: "Sender", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
            password: .change, signOut: true, createAccount: false, signOutAll: false, deactivate: false)
        let proposed = CGSize(width: SheetShellSize.standard.width, height: 900)

        // Act
        let editing = AccountFormModel(facts: facts) { _ in }
        let completed = AccountFormModel(facts: facts) { _ in }
        completed.showPasswordSheet(.changed)
        let editingSize = NSHostingController(rootView: ChangePasswordSheet(model: editing)).sizeThatFits(in: proposed)
        let completedSize = NSHostingController(rootView: ChangePasswordSheet(model: completed)).sizeThatFits(in: proposed)

        // Assert
        #expect(editingSize.width == proposed.width && completedSize.width == proposed.width)
        #expect(editingSize.height < proposed.height)
        #expect(completedSize.height > 0 && completedSize.height < editingSize.height)
    }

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

    /// An account that signed in without a password (single sign-on, a login token) has none to give, so the sheet draws
    /// New and Verify alone, and Continue sends no current password for the server's own stage to ask (3.24.2); a
    /// password sign-in draws Current Password first.
    @Test func currentPasswordOnlyForAPasswordSignIn() throws {
        // Arrange
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let facts = { (asks: Bool) in
            AccountFormFacts(
                account: account, server: "example.org", displayName: "Noor", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
                password: .change, signOut: true, createAccount: false, signOutAll: false, deactivate: false, asksCurrentPassword: asks)
        }

        // Act
        let withoutPassword = Self.secureFields(of: facts(false))
        let withPassword = Self.secureFields(of: facts(true))

        // Assert
        #expect(withoutPassword == [.newPassword, .newPassword], "\(withoutPassword)")
        #expect(withPassword == [.password, .newPassword, .newPassword], "\(withPassword)")
    }

    /// Native editors reject changes while the user is waiting and can edit again on refusal.
    @Test(arguments: [false, true]) func passwordSubmissionLocksEveryVisibleNativeField(asksCurrent: Bool) throws {
        // Arrange
        let account = SettingsAccount(
            key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@sender:example.org"), displayName: nil, access: .member)
        let facts = AccountFormFacts(
            account: account, server: "example.org", displayName: "Sender", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
            password: .change, signOut: true, createAccount: false, signOutAll: false, deactivate: false, asksCurrentPassword: asksCurrent)
        let model = AccountFormModel(facts: facts) { _ in }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false

        // Act
        let available: [[Bool]] = [PasswordSheetState.sending, .editing(newPassword: "Use a stronger password.", other: nil)].map { state in
            model.showPasswordSheet(state)
            let host = NSHostingView(rootView: ChangePasswordSheet(model: model))
            window.contentView = host
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            return Self.descendants(of: host).compactMap { ($0 as? NSSecureTextField)?.isEnabled }
        }
        window.close()

        // Assert
        let count = asksCurrent ? 3 : 2
        #expect(available == [Array(repeating: false, count: count), Array(repeating: true, count: count)])
    }

    /// The content types of the sheet's secure fields over `facts`, top to bottom.
    static func secureFields(of facts: AccountFormFacts) -> [NSTextContentType?] {
        let host = NSHostingView(rootView: ChangePasswordSheet(model: AccountFormModel(facts: facts) { _ in }))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let types = descendants(of: host).compactMap { $0 as? NSSecureTextField }.sorted { top(of: $0, in: host) < top(of: $1, in: host) }.map(\.contentType)
        window.close()
        return types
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
