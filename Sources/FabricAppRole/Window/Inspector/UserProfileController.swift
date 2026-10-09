package import AppKit
package import FabricCore

/// A user's profile in the inspector (ES 1.8.2 `Destination.user`): reached by a user pill, a matrix.to or `matrix:` link
/// to a user, it names the user and offers what one does with a person: write to them (File › New Message's
/// direct chat), verify them (EI 1.24's verification sheet) and report them to the server's administrators.
///
/// ```swift
/// let profile = UserProfileController(user: bob, actions: UserProfileActions(message: { ... }, verify: { ... }))
/// inspector.show(.profile(bob), controller: profile)
/// ```
package final class UserProfileController: NSViewController {
    /// The user shown.
    package let user: UserId
    /// What the buttons do.
    private let actions: UserProfileActions
    /// Send Message.
    package let messageButton = NSButton(title: AppCopy.profileMessage, target: nil, action: nil)
    /// Verify.
    package let verifyButton = NSButton(title: AppCopy.profileVerify, target: nil, action: nil)
    /// Report User.
    package let reportButton = NSButton(title: AppCopy.reportUser, target: nil, action: nil)

    /// The profile of `user`, whose buttons do `actions`.
    package init(user: UserId, actions: UserProfileActions) {
        self.user = user
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The user's ID and the two buttons, top-aligned.
    package override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 600))
        container.setAccessibilityElement(true)
        container.setAccessibilityRole(.group)
        container.setAccessibilityLabel(AppCopy.profileLabel)
        let name = NSTextField(wrappingLabelWithString: user.rawValue)
        name.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        name.setAccessibilityRole(.staticText)
        name.frame = NSRect(x: 16, y: 540, width: 248, height: 40)
        name.autoresizingMask = [.width, .minYMargin]
        messageButton.target = self
        messageButton.action = #selector(message(_:))
        messageButton.setAccessibilityLabel(AppCopy.profileMessage)
        messageButton.frame = NSRect(x: 16, y: 500, width: 248, height: 28)
        messageButton.autoresizingMask = [.width, .minYMargin]
        verifyButton.target = self
        verifyButton.action = #selector(verify(_:))
        verifyButton.setAccessibilityLabel(AppCopy.profileVerify)
        verifyButton.frame = NSRect(x: 16, y: 464, width: 248, height: 28)
        verifyButton.autoresizingMask = [.width, .minYMargin]
        reportButton.target = self
        reportButton.action = #selector(report(_:))
        reportButton.setAccessibilityLabel(AppCopy.reportUser)
        reportButton.frame = NSRect(x: 16, y: 428, width: 248, height: 28)
        reportButton.autoresizingMask = [.width, .minYMargin]
        container.addSubview(name)
        container.addSubview(messageButton)
        container.addSubview(verifyButton)
        container.addSubview(reportButton)
        view = container
    }

    /// Send Message.
    @objc package func message(_ sender: Any?) {
        actions.message(user)
    }

    /// Verify.
    @objc package func verify(_ sender: Any?) {
        actions.verify(user)
    }

    /// Report User.
    @objc package func report(_ sender: Any?) {
        actions.report(user)
    }
}

/// What a profile's buttons do.
package struct UserProfileActions {
    /// Writes to the user.
    package let message: (UserId) -> Void
    /// Verifies the user.
    package let verify: (UserId) -> Void
    /// Reports the user to the server's administrators.
    package let report: (UserId) -> Void

    /// Actions from their closures.
    package init(message: @escaping (UserId) -> Void, verify: @escaping (UserId) -> Void, report: @escaping (UserId) -> Void) {
        self.message = message
        self.verify = verify
        self.report = report
    }
}
