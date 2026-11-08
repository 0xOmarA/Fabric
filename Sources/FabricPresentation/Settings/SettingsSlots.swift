package import FabricAPI
package import FabricCore

/// An account's departure action that W14.13's consent carries out (DESIGN.md 3.24.2, 3.30 "Account departure").
nonisolated package enum AccountDepartureAction: Sendable, Hashable, CaseIterable {
    /// Sign Out of All Devices… (`logout/all`, legacy servers only).
    case signOutOfAllDevices
    /// Deactivate Account… (the native consent on a legacy server).
    case deactivate
}

/// Presents an account's departure consent: W14.13 registers one in the `AccountDepartureSlot` (4.4, CR-W14-25), since
/// it builds after the Settings window that draws the buttons.
@MainActor
package protocol AccountDeparturePresenting: AnyObject {
    /// Shows the consent for `action` of `account` on the Settings window.
    func present(_ action: AccountDepartureAction, for account: AccountKey)
}

/// The slot Account Information's account-ending group opens W14.13's native consent through (3.24.2). While nothing is
/// registered the slot is empty and the two buttons it serves are not drawn: a button that could open nothing is not
/// offered (owner decision 15).
@MainActor
package final class AccountDepartureSlot {
    /// The registered presenter.
    private weak var presenter: (any AccountDeparturePresenting)?

    /// An empty slot.
    package init() {}

    /// Whether a presenter is registered.
    package var isFilled: Bool {
        presenter != nil
    }

    /// W14.13 registers its consent presenter.
    package func register(_ presenter: any AccountDeparturePresenting) {
        self.presenter = presenter
    }

    /// Opens the consent for `action` of `account`; answers whether a presenter took it.
    @discardableResult
    package func present(_ action: AccountDepartureAction, for account: AccountKey) -> SlotAnswer {
        guard let presenter else {
            return .empty
        }
        presenter.present(action, for: account)
        return .handled
    }
}

/// Presents a guest's Create an Account sheet (3.22.11): W14.11 registers one in the `GuestUpgradeSlot`, since it builds
/// after the Settings window whose guest form draws Create Account….
@MainActor
package protocol GuestUpgradePresenting: AnyObject {
    /// Shows the upgrade of the guest `account`.
    func presentUpgrade(of account: AccountKey)
}

/// The slot a guest's Account Information opens W14.11's Create an Account sheet through (3.24.2). While nothing is
/// registered the slot is empty and Create Account… is not drawn: a button that could open nothing is not offered
/// (owner decision 15).
@MainActor
package final class GuestUpgradeSlot {
    /// The registered presenter.
    private weak var presenter: (any GuestUpgradePresenting)?

    /// An empty slot.
    package init() {}

    /// Whether a presenter is registered.
    package var isFilled: Bool {
        presenter != nil
    }

    /// W14.11 registers its presenter.
    package func register(_ presenter: any GuestUpgradePresenting) {
        self.presenter = presenter
    }

    /// Opens the upgrade of `account`; answers whether a presenter took it.
    @discardableResult
    package func present(for account: AccountKey) -> SlotAnswer {
        guard let presenter else {
            return .empty
        }
        presenter.presentUpgrade(of: account)
        return .handled
    }
}

/// Whether a slot's filler took a request.
nonisolated package enum SlotAnswer: Sendable, Equatable {
    /// The filler handled it.
    case handled
    /// Nothing is registered in the slot.
    case empty
}

/// Whether example.org's support document offers a way to reach its support (3.24.8): only an answer that lists a
/// contact or a support page offers it; a read that has not answered or failed does not.
nonisolated package enum SupportOffer: Sendable, Equatable {
    /// Contact Server Support… is drawn.
    case offered
    /// It is not.
    case notOffered
}

/// Answers the support offer of an account and opens its support sheet: W14.13's `supportOffer` and sheet (CR-W14-25).
@MainActor
package protocol RestrictionSupportOffering: AnyObject {
    /// The offer of `account`'s server now.
    func offer(for account: AccountKey) -> SupportOffer
    /// Opens the support sheet of `account`'s server.
    func openSupport(for account: AccountKey)
}

/// The slot the restriction alert of 3.24.8 asks for Contact Server Support…: with nothing registered it answers "not
/// offered", so the alert has OK alone; W14.13 registers its offer here (4.4), as W14.3's menu visibility lets W14.13
/// answer for the Help item.
@MainActor
package final class RestrictionSupportSlot {
    /// The registered offer.
    private weak var offering: (any RestrictionSupportOffering)?

    /// An empty slot.
    package init() {}

    /// W14.13 registers its support offer and sheet.
    package func register(_ offering: any RestrictionSupportOffering) {
        self.offering = offering
    }

    /// The offer for `account`: not offered while nothing is registered.
    package func offer(for account: AccountKey) -> SupportOffer {
        offering?.offer(for: account) ?? .notOffered
    }

    /// Opens `account`'s support sheet; answers whether anything took it.
    @discardableResult
    package func openSupport(for account: AccountKey) -> SlotAnswer {
        guard let offering, offering.offer(for: account) == .offered else {
            return .empty
        }
        offering.openSupport(for: account)
        return .handled
    }
}

/// The alert a Settings operation refused by an account restriction ends in (3.24.8, `M_USER_SUSPENDED` 403 or
/// `M_USER_LOCKED` 401, ES 1.4.5): its title, its one sentence and its buttons, in Slack's single-button anatomy with
/// Contact Server Support… before OK only when the support slot offers it. No restriction alert offers Try Again or
/// sign-in, since signing in again lifts neither.
nonisolated package struct RestrictionAlert: Sendable, Equatable {
    /// The title.
    package let title: String
    /// The sentence.
    package let message: String
    /// The buttons, leading first; OK, the default, last.
    package let buttons: [RestrictionAlertButton]

    /// The alert for `restriction` of `user` on `server`, with the support offer the slot gave.
    package init(_ restriction: AccountRestriction, user: UserId, server: String, support: SupportOffer) {
        switch restriction {
        case .suspended:
            title = "Account Suspended"
            message = "\(server) has suspended \(user.rawValue), so this can't be changed now. You can still read your conversations."
        case .locked:
            title = "Account Locked"
            message =
                "\(server) has locked \(user.rawValue), so this can't be changed now. Your conversations and keys stay on this Mac until the lock is lifted."
        }
        switch support {
        case .offered: buttons = [.contactServerSupport, .ok]
        case .notOffered: buttons = [.ok]
        }
    }
}

/// A button of the restriction alert.
nonisolated package enum RestrictionAlertButton: Sendable, Equatable {
    /// Contact Server Support…, which opens W14.13's support sheet.
    case contactServerSupport
    /// OK, the default.
    case ok

    /// The button's title.
    package var title: String {
        switch self {
        case .contactServerSupport: "Contact Server Support…"
        case .ok: "OK"
        }
    }
}
