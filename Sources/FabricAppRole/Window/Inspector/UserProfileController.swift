package import AppKit
package import FabricCore
package import FabricPresentation
package import FabricSearch
internal import FabricUI

/// A user's profile in the inspector (ES 1.8.2 `Destination.user`): reached by a user pill, a matrix.to or `matrix:` link
/// to a user, it names the user and offers what one does with a person: write to them (File › New Message's
/// direct chat), verify them (EI 1.24's verification sheet) and report them to the server's administrators.
///
/// It opens at once with the user's ID; the profile lookup (`GET /profile/{userId}` through the coordinator's negative
/// cache, ES `profile.yaml`) then names the user by their display name above the ID, and a failed or empty lookup
/// leaves the ID alone.
///
/// ```swift
/// let profile = UserProfileController(user: bob, buttons: [.message, .verify, .report], actions: UserProfileActions(message: { ... }, verify: { ... }))
/// inspector.show(.profile(bob), controller: profile)
/// profile.show(await profiles.profile(of: bob))
/// ```
package final class UserProfileController: NSViewController {
    /// The user shown.
    package let user: UserId
    /// The buttons offered (ES 1.4.7: a guest has no Send Message and no Report User).
    package let buttons: Set<UserProfileButton>
    /// What the buttons do.
    private let actions: UserProfileActions
    /// Send Message.
    package let messageButton = NSButton(title: AppCopy.profileMessage, target: nil, action: nil)
    /// Verify.
    package let verifyButton = NSButton(title: AppCopy.profileVerify, target: nil, action: nil)
    /// Report User.
    package let reportButton = NSButton(title: AppCopy.reportUser, target: nil, action: nil)
    /// The user's name: the display name once the lookup found one, the ID until then.
    package let nameField = NSTextField(wrappingLabelWithString: "")
    /// The user's ID under a display name; empty while the name field shows the ID.
    package let idField = NSTextField(labelWithString: "")
    /// What the profile lookup found, once it ended.
    private var lookup: ProfileLookup?

    /// The profile of `user` with the offered `buttons`, which do `actions`.
    package init(user: UserId, buttons: Set<UserProfileButton>, actions: UserProfileActions) {
        self.user = user
        self.buttons = buttons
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
        let name = nameField
        name.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        name.setAccessibilityRole(.staticText)
        name.frame = NSRect(x: 16, y: 556, width: 248, height: 24)
        name.autoresizingMask = [.width, .minYMargin]
        idField.textColor = FabricColor.color(.secondaryLabel)
        idField.setAccessibilityRole(.staticText)
        idField.frame = NSRect(x: 16, y: 536, width: 248, height: 18)
        idField.autoresizingMask = [.width, .minYMargin]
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
        container.addSubview(idField)
        var top: CGFloat = 500
        for (kind, button) in [(UserProfileButton.message, messageButton), (.verify, verifyButton), (.report, reportButton)] where buttons.contains(kind) {
            button.frame = NSRect(x: 16, y: top, width: 248, height: 28)
            container.addSubview(button)
            top -= 36
        }
        view = container
        applyLookup()
    }

    /// Shows what the profile lookup found; before the view loads it is kept for `loadView()`.
    package func show(_ lookup: ProfileLookup) {
        self.lookup = lookup
        if isViewLoaded {
            applyLookup()
        }
    }

    /// Names the user by the display name the lookup found, the ID under it; otherwise by the ID alone.
    private func applyLookup() {
        if let lookup, let name = RoomCopy.profileName(lookup) {
            nameField.stringValue = name
            idField.stringValue = user.rawValue
        } else {
            nameField.stringValue = user.rawValue
            idField.stringValue = ""
        }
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

/// A button of a user's profile.
package enum UserProfileButton: Hashable, CaseIterable {
    /// Send Message.
    case message
    /// Verify.
    case verify
    /// Report User.
    case report

    /// The buttons a profile offers an account of `capabilities`.
    package static func offered(by capabilities: AccountCapabilities) -> Set<UserProfileButton> {
        Set(
            allCases.filter { button in
                switch button {
                case .message: capabilities.availability(of: .startDirectChat) == .offered
                case .verify: capabilities.availability(of: .verifyOtherDevice) == .offered
                case .report: capabilities.availability(of: .report) == .offered
                }
            })
    }
}
