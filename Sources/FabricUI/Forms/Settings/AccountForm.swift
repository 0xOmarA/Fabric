internal import FabricComponents
package import FabricCore
internal import FabricStrings
package import FabricPresentation
package import FabricMedia
package import AppKit
package import Foundation
package import SwiftUI

/// The sentences of an account's form (3.24.2 to 3.24.4).
nonisolated package enum AccountFormCopy {
    /// Profile.
    package static let profile = "Profile"
    /// Name.
    package static let name = "Name"
    /// Matrix ID.
    package static let matrixID = "Matrix ID"
    /// Online status.
    package static let onlineStatus = "Online status"
    /// Show when I'm online.
    package static let showOnline = "Show when I'm online"
    /// Its help.
    package static let showOnlineHelp = "When this is off, people see you as offline."
    /// Time zone.
    package static let timeZone = "Time zone"
    /// Share my time zone.
    package static let shareTimeZone = "Share my time zone"
    /// Its help.
    package static let shareTimeZoneHelp = "People see your local time in your details."
    /// Email and phone.
    package static let emailAndPhone = "Email and phone"
    /// The empty card.
    package static let noEmailOrPhone = "No email or phone"
    /// The email and phone card's pull-down (3.24.2).
    package static let addContact = "Add Email or Phone Number"
    /// The pull-down's first item.
    package static let addEmail = "Add Email Address…"
    /// The pull-down's second item.
    package static let addPhone = "Add Phone Number…"
    /// The email sheet's title.
    package static let addEmailTitle = "Add email address"
    /// The phone sheet's title.
    package static let addPhoneTitle = "Add phone number"
    /// The email field's label.
    package static let emailAddress = "Email address"
    /// The phone sheet's country pop-up.
    package static let country = "Country"
    /// The phone number field's label.
    package static let phoneNumber = "Phone number"
    /// The code field's label.
    package static let code = "Code"
    /// The code page's line.
    package static func codeSent(to address: String) -> String {
        "Enter the code sent to \(address)."
    }
    /// The exact address confirmed by the code just entered.
    package static func codeConfirmed(for address: String) -> String {
        "Code verified for \(address)."
    }
    /// The code request is still waiting for the server.
    package static let checkingCode = "Verifying code…"
    /// The validated address is on its way to the account.
    package static let addingVerifiedAddress = "Adding this address…"
    /// The account's authentication was cancelled before adding the address.
    package static let addingAddressCancelled = "Adding this address was cancelled."
    /// The code's final add failed and cannot be retried in this session.
    package static let cannotAddAddress = "Fabric couldn't add this address."
    /// The email link page's title.
    package static let checkEmail = "Check your email"
    /// The email link page's line.
    package static func openTheLink(_ server: String) -> String {
        "Open the link in the email from \(server), then click Continue."
    }
    /// The phone confirmation page's line.
    package static func textConfirms(_ server: String) -> String {
        "\(server) will confirm this number. Click Continue after you get its text message."
    }
    /// The existing challenge remains visible while the server resends it.
    package static let resendingContact = "Resending…"
    /// Resend Code.
    package static let resendCode = "Resend Code"
    /// Resend Email.
    package static let resendEmail = "Resend Email"
    /// Resend Text.
    package static let resendText = "Resend Text"
    /// Verify.
    package static let verify = "Verify"
    /// A code that is not the one sent.
    package static let wrongCode = "That code isn't right."
    /// The link was not opened yet.
    package static let linkNotOpened = "The link in the email hasn't been opened yet."
    /// The validation session ended.
    package static let codeExpired = "This code has expired. Send a new one to try again."
    /// `M_THREEPID_IN_USE`.
    package static let addressInUse = "This address is already used by another account."
    /// `M_THREEPID_DENIED`.
    package static func addressDenied(_ server: String) -> String {
        "\(server) doesn't accept this address."
    }
    /// Any other failure of the add.
    package static let addressFailed = "Fabric couldn't add this address. Try again."
    /// The code's `submit_url` named a server Fabric does not send codes to; nothing was sent, and trying again would
    /// send nothing either.
    package static func codeAddressUntrusted(_ server: String) -> String {
        "\(server) asked Fabric to send the code to another server, so nothing was sent."
    }
    /// The server refuses more codes for now (429 or `M_LIMIT_EXCEEDED`).
    package static func codeAttemptsLimited(_ server: String) -> String {
        "\(server) asks you to wait before trying again."
    }
    /// The card while the list is read.
    package static let contactsLoading = "Reading your email addresses and phone numbers…"
    /// The card when the list could not be read.
    package static let contactsFailed = "Fabric couldn't read your email addresses and phone numbers."
    /// Try Again.
    package static let tryAgain = "Try Again"
    /// Password.
    package static let password = "Password"
    /// Change Password….
    package static let changePassword = "Change Password…"
    /// Account.
    package static let account = "Account"
    /// Manage Account….
    package static let manageAccount = "Manage Account…"
    /// Sign Out….
    package static let signOut = "Sign Out…"
    /// Remove Guest Account….
    package static let removeGuest = "Remove Guest Account…"
    /// Sign Out of All Devices….
    package static let signOutAll = "Sign Out of All Devices…"
    /// Deactivate Account….
    package static let deactivate = "Deactivate Account…"
    /// Create Account….
    package static let createAccount = "Create Account…"
    /// The guest's line under Create Account….
    package static let guestLine = "With a full account you can also set a photo and a status, add email and phone, and block people."
    /// Server.
    package static let server = "Server"
    /// Identity server.
    package static let identityServer = "Identity server"
    /// Its description.
    package static let identityServerDescription = "Used to find people, and to let people find you, by email address or phone number."
    /// Ask When Needed.
    package static let askWhenNeeded = "Ask when needed"
    /// None.
    package static let none = "None"
    /// The Account pop-up's label.
    package static let accountPopUp = "Account"

    /// The help line of a server-managed name.
    package static func nameManaged(_ server: String) -> String {
        "\(server) manages your name."
    }

    /// The profile photo, as VoiceOver names it.
    package static let profilePhoto = "Profile photo"
    /// The photo menu's first item (3.24.2).
    package static let choosePhoto = "Choose Photo…"
    /// The photo menu's item while the account has a photo.
    package static let removePhoto = "Remove Photo"
    /// The profile photo's VoiceOver action that opens the picture panel (3.24.2: "the action Choose Photo").
    package static let choosePhotoAction = "Choose Photo"
    /// The band across the photo's lower third on hover and focus.
    package static let edit = "Edit"
    /// The Photo sheet's title (3.24.2).
    package static let photoSheetTitle = "Photo"
    /// The Photo sheet's zoom slider, as VoiceOver names it.
    package static let zoom = "Zoom"
    /// The Photo sheet's picture, as VoiceOver names it; its arrow keys move it inside the circle.
    package static let photoPosition = "Photo position"
    /// The Photo sheet picture's actions that move it inside the circle, as VoiceOver's Actions rotor offers them; the
    /// arrow keys do the same.
    package static let photoMoveUp = "Move Up"
    /// Moves the picture down.
    package static let photoMoveDown = "Move Down"
    /// Moves the picture left.
    package static let photoMoveLeft = "Move Left"
    /// Moves the picture right.
    package static let photoMoveRight = "Move Right"
    /// The Photo sheet's Save.
    package static let save = "Save"
    /// The question before an emptied display name is saved.
    package static let removeNameQuestion = "Remove your display name? People will see your user ID instead."
    /// Its confirming button.
    package static let removeName = "Remove"
    /// The help line of a server-managed photo.
    package static func photoManaged(_ server: String) -> String {
        "\(server) manages your photo."
    }

    /// A chosen photo whose file is larger than the server's upload limit.
    package static func photoTooLarge(_ server: String) -> String {
        "This photo is larger than \(server) accepts."
    }

    /// A chosen file that is not a picture Fabric reads.
    package static let photoUnreadable = "Fabric can't read this picture."
    /// A photo that could not be changed.
    package static let photoFailed = "Fabric couldn't change your photo."

    /// The line in Online status's place on a server that has presence switched off.
    package static func presenceOff(_ server: String) -> String {
        L10n.accountPresenceOff(server: server)
    }

    /// The line of a server that lets no app change the password.
    package static func passwordManaged(_ server: String) -> String {
        "\(server) doesn't allow changing your password here."
    }

    /// The line of an OAuth server without an account page.
    package static func noAccountPage(_ server: String) -> String {
        "\(server) doesn't let apps change your password, email or phone, or deactivate your account."
    }

    /// Manage Account…'s help line.
    package static func manageAccountHelp(_ server: String) -> String {
        "Change your password, email and phone, or deactivate your account, on \(server)'s website."
    }

    /// The Status field's label.
    package static let status = "Status"
    /// The Status field's placeholder.
    package static let statusPlaceholder = "Add a status"
    /// The Status field's help while Show when I'm online is off.
    package static let statusNeedsOnline = "People see your status only while Show when I'm online is on."
    /// A name that could not be changed.
    package static let nameFailed = "Fabric couldn't change your name."
    /// A status that could not be changed.
    package static let statusFailed = "Fabric couldn't change your status."
    /// Show when I'm online that could not be changed.
    package static let showOnlineFailed = "Fabric couldn't change whether people see you online."
    /// Online status when whether people see the account online could not be read.
    package static let presenceUnreadable = "Fabric couldn't read whether people see you online."
    /// The account's own status could not be read from the server.
    package static let statusUnreadable = "Fabric couldn't read your status."
    /// What VoiceOver reads before an email address of the card.
    package static let emailKind = "Email"
    /// What VoiceOver reads before a phone number of the card.
    package static let phoneKind = "Phone"

    /// An address as the card shows it: a phone number, which the server lists as its international digits, with the
    /// "+" that makes it read as one (V1N-5: "447700900123"); an email as it is.
    package static func shown(_ address: String, kind: ContactKind?) -> String {
        let digits = address.hasPrefix("+") ? String(address.dropFirst()) : address
        guard kind == .phone, !digits.isEmpty, digits.allSatisfy(\.isNumber) else {
            return address
        }
        return PhoneGrouping.grouped(digits)
    }

    /// What VoiceOver reads before an address of `kind`.
    package static func spokenKind(_ kind: ContactKind) -> String {
        switch kind {
        case .email: emailKind
        case .phone: phoneKind
        }
    }
    /// Share my time zone that could not be changed.
    package static let timeZoneFailed = "Fabric couldn't change whether people see your time zone."
    /// A change that needs a full account.
    package static let needsFullAccount = "This needs a full account."
    /// The Change Password sheet's title.
    package static let changePasswordTitle = "Change password"
    /// Current Password.
    package static let currentPassword = "Current password"
    /// New Password.
    package static let newPassword = "New password"
    /// Verify Password.
    package static let verifyPassword = "Verify password"
    /// The help line under New Password (client-server `_index.md` "Password management").
    package static let passwordHelp = "Use at least 8 characters with upper- and lower-case letters, a number and a symbol."
    /// The checkbox that signs the other devices out.
    package static let signOutOthers = "Sign out of your other devices"
    /// New and Verify differ.
    package static let passwordsDiffer = "The passwords don't match."
    /// The sheet's end.
    package static let passwordChanged = "Your password was changed."
    /// A password change that failed.
    package static let passwordFailed = "Fabric couldn't change your password."

    /// A password change that failed, then why: what the server said when it refused and gave a reason (C-426: the
    /// sheet said only "The server refused the request." though the server had named why), else `notice`'s sentence.
    package static func passwordFailed(_ notice: ConnectionNotice?, said: UserText?) -> String {
        if let said, case let words = said.revealForDisplay().trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty {
            return passwordFailed + " " + serverSaid(words)
        }
        return notice.map { passwordFailed + " " + AuthCopy.connection($0) } ?? passwordFailed
    }

    /// "The server said: “…”".
    static func serverSaid(_ words: String) -> String {
        "The server said: \u{201C}\(words)\u{201D}"
    }
    /// Cancel.
    package static let cancel = "Cancel"
    /// Continue.
    package static let continueTitle = "Continue"
    /// Done.
    package static let done = "Done"

    /// The parts a new password still needs, as a sentence ("Add a number and a symbol.").
    package static func passwordNeeds(_ parts: [String]) -> String {
        guard let last = parts.last, parts.count > 1 else {
            return "Add \(parts.first ?? "more characters")."
        }
        return "Add \(parts.dropLast().joined(separator: ", ")) and \(last)."
    }

    /// The server refused the new password as too weak.
    package static func passwordTooWeak(_ server: String) -> String {
        "\(server) says this password is too weak."
    }
}

/// A row of the form whose write to the server can fail (3.24 "Pane layout": the failure shows as an inline error line
/// under the row, which returns to the stored value).
nonisolated package enum AccountFormRow: Sendable, Hashable {
    /// The Name field.
    case name
    /// The profile photo.
    case photo
    /// Show when I'm online.
    case showOnline
    /// The Status field.
    case status
    /// Share my time zone.
    case timeZone
    /// The email and phone list.
    case contacts
}

/// A write of the form that failed: the row, why, what Try Again does (nothing when asking again gets the same
/// answer), and the attempt it was, so the row draws its stored value again after each failure.
nonisolated package struct AccountFormFailure: Sendable, Hashable {
    /// The row.
    package let row: AccountFormRow
    /// Why, ending with a period.
    package let sentence: String
    /// What Try Again does.
    package let retry: AccountFormAction?
    /// The failure's number.
    package let attempt: Int

    /// A failure of its parts.
    package init(row: AccountFormRow, sentence: String, retry: AccountFormAction?, attempt: Int) {
        self.row = row
        self.sentence = sentence
        self.retry = retry
        self.attempt = attempt
    }
}

/// What the Password section says under Change Password… about a change whose sheet was closed before it ended (audit
/// once-and-order-2, G5-2): its result is never shown on a sheet opened afterwards, and never reopens the closed one.
nonisolated package enum PasswordLine: Sendable, Hashable {
    /// "Your password was changed."
    case changed
    /// Why the change failed, ending with a period.
    case failed(String)
}

/// Where the Change Password sheet stands (3.24.2).
nonisolated package enum PasswordSheetState: Sendable, Hashable {
    /// The fields, with the sentence under New Password (a weak password) or under the buttons (any other end).
    case editing(newPassword: String?, other: String?)
    /// Continue sent the change.
    case sending
    /// "Your password was changed." and Done.
    case changed
}

/// How an account changes its password (3.24.1).
nonisolated package enum PasswordOffer: Sendable, Hashable {
    /// Change Password… (legacy, `m.change_password` absent or enabled).
    case change
    /// The server manages it (legacy with `enabled: false`).
    case managed
    /// Manage Account… on an OAuth server with an account page.
    case accountPage
    /// An OAuth server without an account page.
    case noAccountPage
    /// Not known yet: the server's facts are being read.
    case unknown
}

/// The email and phone list as the server last answered (3.24.2): "No Email or Phone" only for an answer that lists none.
nonisolated package enum ContactsCard: Sendable, Hashable {
    /// The list is being read.
    case loading
    /// The server's list, with each address's kind where the server named one this build knows.
    case listed([String], kinds: [String: ContactKind] = [:])
    /// The read failed; Try Again reads it again.
    case failed

    /// The card's rows.
    package var addresses: [String] {
        if case .listed(let addresses, _) = self {
            return addresses
        }
        return []
    }

    /// Whether `address` is an email address or a phone number, nil when the server named a medium this build does not
    /// know: its row draws the kind's symbol and VoiceOver reads the kind (C-284).
    package func kind(of address: String) -> ContactKind? {
        if case .listed(_, let kinds) = self {
            return kinds[address]
        }
        return nil
    }

    /// The card's one line in place of rows: the empty, loading or failed line.
    package var line: String {
        switch self {
        case .loading: AccountFormCopy.contactsLoading
        case .listed: AccountFormCopy.noEmailOrPhone
        case .failed: AccountFormCopy.contactsFailed
        }
    }
}

/// What an account's form shows (3.24.2, 3.24.4), read by the composition from the account's profile, presence,
/// contacts and server facts. A row whose value is nil is absent.
nonisolated package struct AccountFormFacts: Sendable, Equatable {
    /// The account.
    package var account: SettingsAccount
    /// The server's name ("example.org").
    package var server: String
    /// The display name the profile holds.
    package var displayName: String
    /// Whether the server lets the name be changed.
    package var nameEditable: Bool
    /// Whether the photo's menu offers Choose Photo… (a full account whose server lets the photo be changed).
    package var photoEditable: Bool
    /// Whether the server manages the photo, which the help line under it says; false while its facts are unread.
    package var photoManaged: Bool
    /// Whether the menu offers Remove Photo: the account has a photo and its server removes profile fields (v1.16 or
    /// later, `deleteProfileField`).
    package var hasPhoto: Bool
    /// The account's photo (`avatar_url`), which the 64 pt photo draws once its picture arrives; nil draws the monogram.
    package var photo: MxcUri?
    /// Whether a photo chosen in the Photo sheet is uploading (3.24.2: the photo at 50 percent under a spinner).
    package var photoUploading: Bool
    /// Show when I'm online, once read; nil also on a server that has presence switched off (`presenceOff`).
    package var showOnline: Bool?
    /// Whether the account's server has presence switched off: Online status holds one line saying so in place of its
    /// checkbox and Status field.
    package var presenceOff: Bool
    /// Whether whether people see the account online could not be read from its store: Online status says so with Try
    /// Again, in place of its checkbox and Status field, rather than leaving the section out (C-287).
    package var presenceUnreadable: Bool
    /// Whether the account's own status could not be read: the Status field gives way to the line saying so.
    package var statusUnreadable = false
    /// Share my time zone, when the server offers `m.tz` (full accounts, v1.16 or later).
    package var shareTimeZone: Bool?
    /// The email and phone card, when the account may have addresses (full accounts); nil while absent.
    package var contacts: ContactsCard?
    /// Whether the card's Add Email or Phone Number pull-down is enabled (the server lets the account add addresses
    /// here, and Fabric is online); it is drawn under the card in every state.
    package var addsContacts: Bool
    /// Whether the server lets addresses be added here (3.24.1): the pull-down is drawn only when it does (an OAuth
    /// server's account page counts), its place takes the server's line when it does not, and nothing shows while
    /// the server's facts are unread. The composition always sets it; drawn by default for forms built without it.
    package var contactChanges: ContactChangesShown = .offered
    /// Whether each listed address has its remove button (the server lets the account remove addresses here).
    package var removesContacts: Bool
    /// Whether a guest's Remove Guest Account… is disabled because its upgrade attempt runs ("Creating your account…").
    package var removalBlocked: Bool
    /// How the password changes (full accounts).
    package var password: PasswordOffer?
    /// Whether Change Password asks for the current password: false for an account that signed in without one (single
    /// sign-on, a login token), true for a password sign-in and for one Fabric has no record of (DESIGN 3.24.2).
    package var asksCurrentPassword: Bool
    /// Whether Sign Out… (Remove Guest Account… for a guest) is offered.
    package var signOut: Bool
    /// Whether a guest's Create Account… is offered.
    package var createAccount: Bool
    /// Whether Sign Out of All Devices… is offered (legacy servers, its consent registered).
    package var signOutAll: Bool
    /// Whether Deactivate Account… is offered.
    package var deactivate: Bool
    /// The status message (full accounts, once read); nil while absent.
    package var status: String?
    /// The last failed write of each row, until a write of the same row succeeds (audit once-and-order-2, G5-1).
    package var failures: [AccountFormRow: AccountFormFailure]
    /// The result of a password change whose sheet was closed before it ended; nil when there is none to say.
    package var passwordLine: PasswordLine?
    /// Server Settings' identity server section, when the account may use one (3.24.4); nil while absent.
    package var identityServer: IdentityServerFacts?
    /// "Let people find me" on the email and phone card (3.24.2); nil while the boxes are not drawn.
    package var findMe: FindMeFacts?

    /// Facts of their parts.
    package init(
        account: SettingsAccount, server: String, displayName: String, nameEditable: Bool, showOnline: Bool?, shareTimeZone: Bool?, contacts: ContactsCard?,
        password: PasswordOffer?, signOut: Bool, createAccount: Bool, signOutAll: Bool, deactivate: Bool, status: String? = nil,
        failures: [AccountFormRow: AccountFormFailure] = [:], addsContacts: Bool = false, removalBlocked: Bool = false, asksCurrentPassword: Bool = true,
        photoEditable: Bool = false, photoManaged: Bool = false, hasPhoto: Bool = false, photo: MxcUri? = nil, photoUploading: Bool = false,
        removesContacts: Bool = false, presenceOff: Bool = false, presenceUnreadable: Bool = false, passwordLine: PasswordLine? = nil
    ) {
        self.passwordLine = passwordLine
        self.presenceOff = presenceOff
        self.presenceUnreadable = presenceUnreadable
        self.photo = photo
        self.photoUploading = photoUploading
        self.removesContacts = removesContacts
        self.photoEditable = photoEditable
        self.photoManaged = photoManaged
        self.hasPhoto = hasPhoto
        self.asksCurrentPassword = asksCurrentPassword
        self.addsContacts = addsContacts
        self.removalBlocked = removalBlocked
        self.account = account
        self.server = server
        self.displayName = displayName
        self.nameEditable = nameEditable
        self.showOnline = showOnline
        self.shareTimeZone = shareTimeZone
        self.contacts = contacts
        self.password = password
        self.signOut = signOut
        self.createAccount = createAccount
        self.signOutAll = signOutAll
        self.deactivate = deactivate
        self.status = status
        self.failures = failures
    }

    /// The failure of `row`, when its last write failed.
    package func failure(of row: AccountFormRow) -> AccountFormFailure? {
        failures[row]
    }
}

/// An account action the form's buttons and rows carry out.
nonisolated package enum AccountFormAction: Sendable, Hashable {
    /// Set the display name.
    case setName(String)
    /// Choose Photo…'s open panel (`FileChoosing.choosePicture`) gave this picture file, which opens the Photo sheet.
    case choosePhoto(URL)
    /// The Photo sheet's Save: the sheet's picture, cropped to the square behind its circle, becomes the profile photo.
    case savePhoto(ProfilePhotoCrop)
    /// The Photo sheet's Cancel: nothing is uploaded.
    case closePhotoSheet
    /// Remove Photo.
    case removePhoto
    /// Set the status message; empty clears it.
    case setStatus(String)
    /// Show when I'm online.
    case showOnline(Bool)
    /// Online status's Try Again: whether people see the account online is read again.
    case readPresence
    /// Share my time zone.
    case shareTimeZone(Bool)
    /// Change Password…: opens its sheet.
    case changePassword
    /// The sheet's Continue: the current password (empty when not asked), the new one, and whether the other devices
    /// are signed out.
    case submitPassword(current: String, new: String, signOutOthers: Bool)
    /// The sheet's Cancel or Done.
    case closePasswordSheet
    /// Manage Account….
    case manageAccount
    /// Sign Out… (or Remove Guest Account…).
    case signOut
    /// Sign Out of All Devices….
    case signOutAll
    /// Deactivate Account….
    case deactivate
    /// Create Account… (a guest).
    case createAccount
    /// A departure consent's destructive button: carries out `action`, erasing the user's messages when `erase` says so.
    case confirmDeparture(AccountDepartureAction, erase: Bool)
    /// The progress row's Cancel: removes the departure's intent before it can leave.
    case cancelDeparture
    /// An outcome's Cancel Request: removes a request still waiting on this Mac.
    case cancelDepartureRequest
    /// A departure consent's Cancel, close × or OK.
    case closeDepartureSheet
    /// Create an Account's Continue with the new password.
    case submitUpgrade(password: String)
    /// Create an Account's Cancel, close × or Done.
    case closeUpgradeSheet
    /// Create New Account… when the server does not upgrade guests: the sign-in for another account.
    case createNewAccount
    /// Try Again on a failed read of the email and phone list.
    case readContacts
    /// Add Email Address… or Add Phone Number…: opens the add sheet.
    case addContact(ContactKind)
    /// A listed address's remove button: asks first, then removes it from the account.
    case removeContact(String)
    /// The add sheet's Continue on its first page: asks the server to validate the address.
    case submitContact(ContactEntry)
    /// Verify on the code page: the typed code.
    case submitContactCode(String)
    /// Resend Code, Resend Email or Resend Text.
    case resendContact
    /// Continue on the link page: adds the address the server confirmed.
    case finishContact
    /// The add sheet's Cancel or close ×.
    case closeContactSheet
    /// The identity server section's pop-up and sheet (3.24.4).
    case identityServer(IdentityServerAction)
    /// A find-me box: lets people find the account by the address (true) or stops it (false).
    case findMe(String, Bool)
    /// The find-me sheet's Continue with the typed code, empty when none was typed.
    case submitFindMeCode(String)
    /// The find-me sheet's Cancel or close ×.
    case closeFindMeSheet
}

/// Whether the email and phone card offers adding addresses (3.24.1; `m.3pid_changes`): never a control the server
/// cannot honour.
nonisolated package enum ContactChangesShown: Sendable, Hashable {
    /// The pull-down is drawn.
    case offered
    /// The server does not let addresses be changed here: its line in the pull-down's place.
    case managed
    /// The server's facts are unread: neither.
    case unknown
}

/// Which address the email and phone card's pull-down adds (3.24.2).
nonisolated package enum ContactKind: Sendable, Hashable {
    /// An email address.
    case email
    /// A phone number.
    case phone
}

/// What the add sheet's first page sends: an email address, or a phone number with its country (an ISO 3166 region).
nonisolated package enum ContactEntry: Sendable, Hashable {
    /// An email address, as typed.
    case email(String)
    /// A phone number in `country`.
    case phone(country: String, number: String)
}

/// The challenge method selected by the server.
nonisolated package enum ContactValidationMethod: Sendable, Hashable {
    /// Fabric submits a code to the server's validation URL.
    case code
    /// The server validates the address outside Fabric, through its email or text.
    case link
}

/// Where the add-address sheet stands (3.24.2): the address being typed, sent, the code page, the page that waits for
/// the server's own confirmation (an email link or a text), or the address being added; each page may carry the inline
/// error line of the last step.
nonisolated package enum ContactSheetState: Sendable, Hashable {
    /// The first page, with the last request's problem.
    case entering(ContactKind, problem: String?)
    /// The validation is being asked for.
    case sending(ContactKind)
    /// The code page for `address`.
    case enterCode(ContactKind, address: String, problem: String?)
    /// The code page remains while the server checks the submitted code.
    case verifying(ContactKind, address: String)
    /// The confirmed code stays visible after the final add could not complete.
    case verifiedCode(ContactKind, address: String, problem: String?, canRetry: Bool)
    /// The page that waits for the server's confirmation of `address`.
    case confirming(ContactKind, address: String, problem: String?)
    /// The existing validation message is being sent again through the same challenge.
    case resending(ContactKind, address: String, via: ContactValidationMethod)
    /// The address is being added.
    case finishing(ContactKind, address: String, via: ContactValidationMethod)

    /// The kind of address the sheet adds.
    package var kind: ContactKind {
        switch self {
        case .entering(let kind, _), .sending(let kind), .enterCode(let kind, _, _), .verifying(let kind, _),
            .verifiedCode(let kind, _, _, _), .confirming(let kind, _, _), .resending(let kind, _, _), .finishing(let kind, _, _): kind
        }
    }

    /// The current challenge's next resend state. Only the input pages can enter it.
    package var startResending: Self? {
        switch self {
        case .enterCode(let kind, let address, _): .resending(kind, address: address, via: .code)
        case .confirming(let kind, let address, _): .resending(kind, address: address, via: .link)
        default: nil
        }
    }

    /// A resend refused by the server returns to the same address and verification method.
    package func resendRefused(_ sentence: String) -> Self {
        switch self {
        case .resending(let kind, let address, via: .code): .enterCode(kind, address: address, problem: sentence)
        case .resending(let kind, let address, via: .link): .confirming(kind, address: address, problem: sentence)
        default: self
        }
    }

}

/// An account's form model: the facts the composition read and the action it carries out.
///
/// ```swift
/// let form = AccountFormModel(facts: facts) { action in perform(action) }
/// ```
package final class AccountFormModel: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The facts.
    private var storedFacts: AccountFormFacts
    /// The Change Password sheet, while it shows.
    private var storedPasswordSheet: PasswordSheetState?
    /// The add-address sheet, while it shows.
    private var storedContactSheet: ContactSheetState?
    /// The Photo sheet, while it shows.
    private var storedPhotoSheet: ProfilePhotoDraft?
    /// The picture of the account's photo, once it arrived.
    private var storedPhotoPicture: ProfilePhotoPicture?
    /// A departure consent, while it shows.
    private var storedDepartureSheet: DepartureSheetState?
    /// A guest's Create an Account sheet, while it shows.
    private var storedUpgradeSheet: GuestUpgradeSheetState?
    /// The Identity Server sheet, while it shows.
    private var storedIdentityServerSheet: IdentityServerSheetState?
    /// The question before leaving an identity server, while it shows.
    private var storedIdentityServerLeave: IdentityServerLeaveState?
    /// The identity server's terms sheet, while it shows.
    private var storedTermsSheet: IdentityTermsShown?
    /// The question before leaving an identity server that may find the account, while it shows.
    package var identityServerLeave: IdentityServerLeaveState? {
        registrar.access(self, keyPath: \.identityServerLeave)
        return storedIdentityServerLeave
    }

    /// Shows the question in `state`, or closes it.
    package func showIdentityServerLeave(_ state: IdentityServerLeaveState?) {
        guard state != storedIdentityServerLeave else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.identityServerLeave) {
            storedIdentityServerLeave = state
        }
    }

    /// The find-me confirmation sheet, while it shows.
    private var storedFindMeSheet: FindMeSheetState?
    /// Carries out an action.
    package let perform: (AccountFormAction) -> Void
    /// Asks for Choose Photo…'s picture.
    private let chooser: any FileChoosing

    /// A form over `facts` whose Choose Photo… asks `chooser` (the system's open panel by default).
    package init(facts: AccountFormFacts, chooser: any FileChoosing = PanelFileChooser(), perform: @escaping (AccountFormAction) -> Void) {
        storedFacts = facts
        self.chooser = chooser
        self.perform = perform
    }

    /// Choose Photo…: the system's open panel for one picture, which offers images only, as a sheet on `window`, the
    /// Settings window the form is in (`FilePanels`), so it shows where that window was placed; the chosen file opens
    /// the Photo sheet, and a file that is not a picture Fabric reads ends in the photo's failure line.
    package func choosePhoto(on window: NSWindow?) {
        chooser.choosePicture(on: window) { [perform] file in
            if let file {
                perform(.choosePhoto(file))
            }
        }
    }

    /// The action the form offers for this command, using the same facts as its controls.
    package func shortcutAction(_ shortcut: AccountSettingsShortcut, on host: NSWindow?) -> (() -> Void)? {
        let action: AccountFormAction
        switch shortcut {
        case .changePassword where facts.password == .change: action = .changePassword
        case .manageAccount where facts.password == .accountPage: action = .manageAccount
        case .signOut where facts.signOut && !facts.removalBlocked: action = .signOut
        case .signOutAll where facts.signOutAll: action = .signOutAll
        case .deactivate where facts.deactivate: action = .deactivate
        case .createAccount where facts.account.isGuest && facts.createAccount: action = .createAccount
        case .choosePhoto where facts.photoEditable && !facts.photoUploading:
            return { [weak self, weak host] in self?.choosePhoto(on: host) }
        case .removePhoto where facts.photoEditable && !facts.photoUploading && facts.hasPhoto: action = .removePhoto
        case .toggleOnline where !facts.presenceOff:
            guard let online = facts.showOnline else { return nil }
            action = .showOnline(!online)
        case .shareTimeZone:
            guard let shares = facts.shareTimeZone else { return nil }
            action = .shareTimeZone(!shares)
        case .addEmail where facts.contacts != nil && facts.contactChanges == .offered && facts.addsContacts: action = .addContact(.email)
        case .addPhone where facts.contacts != nil && facts.contactChanges == .offered && facts.addsContacts: action = .addContact(.phone)
        case .retryContacts where facts.contacts == .failed: action = .readContacts
        default: return nil
        }
        return { [weak self] in self?.perform(action) }
    }

    /// The facts shown.
    package var facts: AccountFormFacts {
        registrar.access(self, keyPath: \.facts)
        return storedFacts
    }

    /// The composition read new facts.
    package func show(_ facts: AccountFormFacts) {
        guard facts != storedFacts else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.facts) {
            storedFacts = facts
        }
    }

    /// The Change Password sheet, while it shows.
    package var passwordSheet: PasswordSheetState? {
        registrar.access(self, keyPath: \.passwordSheet)
        return storedPasswordSheet
    }

    /// Shows the Change Password sheet in `state`, or closes it.
    package func showPasswordSheet(_ state: PasswordSheetState?) {
        guard state != storedPasswordSheet else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.passwordSheet) {
            storedPasswordSheet = state
        }
    }

    /// The add-address sheet, while it shows.
    package var contactSheet: ContactSheetState? {
        registrar.access(self, keyPath: \.contactSheet)
        return storedContactSheet
    }

    /// Shows the add-address sheet in `state`, or closes it.
    package func showContactSheet(_ state: ContactSheetState?) {
        guard state != storedContactSheet else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.contactSheet) {
            storedContactSheet = state
        }
    }

    /// The Photo sheet's picture, while the sheet shows.
    package var photoSheet: ProfilePhotoDraft? {
        registrar.access(self, keyPath: \.photoSheet)
        return storedPhotoSheet
    }

    /// Shows the Photo sheet for `draft`, or closes it.
    package func showPhotoSheet(_ draft: ProfilePhotoDraft?) {
        guard draft != storedPhotoSheet else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.photoSheet) {
            storedPhotoSheet = draft
        }
    }

    /// The picture of the account's photo, once it arrived: the photo of `facts.photo` it shows, and its image.
    package var photoPicture: ProfilePhotoPicture? {
        registrar.access(self, keyPath: \.photoPicture)
        return storedPhotoPicture
    }

    /// The picture the 64 pt photo draws now: the arrived picture of the facts' photo; nil while it draws the monogram.
    package var drawnPhoto: CGImage? {
        ProfilePhotoLook(facts: facts, picture: photoPicture).picture
    }

    /// Shows `picture` as the account's photo, or none.
    package func showPhotoPicture(_ picture: ProfilePhotoPicture?) {
        guard picture != storedPhotoPicture else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.photoPicture) {
            storedPhotoPicture = picture
        }
    }

    /// The departure consent, while it shows.
    package var departureSheet: DepartureSheetState? {
        registrar.access(self, keyPath: \.departureSheet)
        return storedDepartureSheet
    }

    /// Shows the departure consent in `state`, or closes it.
    package func showDepartureSheet(_ state: DepartureSheetState?) {
        guard state != storedDepartureSheet else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.departureSheet) {
            storedDepartureSheet = state
        }
    }

    /// The Identity Server sheet, while it shows.
    package var identityServerSheet: IdentityServerSheetState? {
        registrar.access(self, keyPath: \.identityServerSheet)
        return storedIdentityServerSheet
    }

    /// Shows the Identity Server sheet in `state`, or closes it.
    package func showIdentityServerSheet(_ state: IdentityServerSheetState?) {
        guard state != storedIdentityServerSheet else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.identityServerSheet) {
            storedIdentityServerSheet = state
        }
    }

    /// The find-me confirmation sheet, while it shows.
    package var findMeSheet: FindMeSheetState? {
        registrar.access(self, keyPath: \.findMeSheet)
        return storedFindMeSheet
    }

    /// Shows the find-me confirmation sheet in `state`, or closes it.
    package func showFindMeSheet(_ state: FindMeSheetState?) {
        guard state != storedFindMeSheet else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.findMeSheet) {
            storedFindMeSheet = state
        }
    }

    /// The identity server's terms sheet, while it shows.
    package var termsSheet: IdentityTermsShown? {
        registrar.access(self, keyPath: \.termsSheet)
        return storedTermsSheet
    }

    /// Shows the terms sheet for `terms`, or closes it.
    package func showTermsSheet(_ terms: IdentityTermsShown?) {
        guard terms != storedTermsSheet else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.termsSheet) {
            storedTermsSheet = terms
        }
    }

    /// A guest's Create an Account sheet, while it shows.
    package var upgradeSheet: GuestUpgradeSheetState? {
        registrar.access(self, keyPath: \.upgradeSheet)
        return storedUpgradeSheet
    }

    /// Shows Create an Account in `state`, or closes it.
    package func showUpgradeSheet(_ state: GuestUpgradeSheetState?) {
        guard state != storedUpgradeSheet else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.upgradeSheet) {
            storedUpgradeSheet = state
        }
    }
}

/// Account Information (3.24.2): profile, online status, time zone, email and phone, password, and the account-ending
/// buttons; a guest's form has Create Account…, Name, Matrix ID, Show when I'm online and Remove Guest Account….
struct AccountInformationTab: View {
    /// The form.
    let model: AccountFormModel
    /// The window's navigation, whose focus request the Status field takes.
    let settings: SettingsModel?
    /// The display options' contrast, for the placeholder rows.
    @Environment(\.fabricContrast) private var contrast

    /// The rows standing in for addresses while the list is read (C-282).
    static let placeholderRows = ["placeholder-1", "placeholder-2"]

    /// The tab.
    var body: some View {
        let facts = model.facts
        let guest = facts.account.isGuest
        VStack(alignment: .leading, spacing: 0) {
            if guest, facts.createAccount {
                PrefsButtonRow([PrefsButton(AccountFormCopy.createAccount, reach: .others) { model.perform(.createAccount) }])
                PrefsText(AccountFormCopy.guestLine, role: .prefsHelp, colour: .fixed(.metaText))
                PrefsSectionDivider()
            }
            profile(facts)
            if facts.presenceOff {
                PrefsSectionDivider()
                PrefsSection(AccountFormCopy.onlineStatus) {
                    PrefsStatusLine(AccountFormCopy.presenceOff(facts.server))
                }
            } else if facts.presenceUnreadable {
                PrefsSectionDivider()
                PrefsSection(AccountFormCopy.onlineStatus) {
                    PrefsErrorLine(AccountFormCopy.presenceUnreadable, retry: { model.perform(.readPresence) })
                }
            } else if let showOnline = facts.showOnline {
                PrefsSectionDivider()
                PrefsSection(AccountFormCopy.onlineStatus) {
                    PrefsCheckboxRow(
                        AccountFormCopy.showOnline, help: AccountFormCopy.showOnlineHelp,
                        isOn: Binding(get: { showOnline }, set: { model.perform(.showOnline($0)) }))
                    if let failure = facts.failure(of: .showOnline) {
                        let confirmed = showOnline ? "People can still see when you’re online." : "People still see you as offline."
                        let requested = if case .showOnline(let shows)? = failure.retry {
                            shows ? "Try Again will show when you’re online." : "Try Again will hide when you’re online."
                        } else { "" }
                        let sentence = [failure.sentence, confirmed, requested].filter { !$0.isEmpty }.joined(separator: " ")
                        PrefsErrorLine(sentence, retry: failure.retry.map { action in { model.perform(action) } })
                    }
                    if facts.statusUnreadable {
                        PrefsErrorLine(AccountFormCopy.statusUnreadable, retry: { model.perform(.readPresence) })
                    } else if let status = facts.status {
                        StatusFieldRow(value: status, enabled: showOnline, settings: settings) { model.perform(.setStatus($0)) }
                            .id(facts.failure(of: .status)?.attempt ?? 0)
                        failureLine(facts, .status)
                    }
                }
            }
            if let share = facts.shareTimeZone {
                PrefsSectionDivider()
                PrefsSection(AccountFormCopy.timeZone) {
                    PrefsCheckboxRow(
                        AccountFormCopy.shareTimeZone, help: AccountFormCopy.shareTimeZoneHelp,
                        isOn: Binding(get: { share }, set: { model.perform(.shareTimeZone($0)) }))
                    failureLine(facts, .timeZone)
                }
            }
            if let contacts = facts.contacts {
                PrefsSectionDivider()
                PrefsSection(AccountFormCopy.emailAndPhone) {
                    if contacts == .loading {
                        // Two address-shaped rows in the card's outline while the list is read, then the words, so a
                        // load never looks like an empty list (C-282).
                        PrefsListCard(rows: Self.placeholderRows, empty: "") { _ in
                            FormRowPlaceholder(ink: Color(nsColor: FabricColor.color(.fixed(.skeleton), contrast: contrast)))
                        }
                        .accessibilityHidden(true)
                        PrefsStatusLine(AccountFormCopy.contactsLoading).padding(.bottom, 10)
                    } else {
                    PrefsListCard(
                        rows: contacts.addresses, empty: contacts.line,
                        removal: facts.removesContacts
                            ? PrefsRowRemoval(label: { L10n.contactRemoveLabel(address: $0) }, action: { model.perform(.removeContact($0)) }) : nil
                    ) { address in
                        FindMeAddressRow(model: model, address: address, kind: contacts.kind(of: address), findMe: facts.findMe)
                    }
                    .padding(.bottom, contacts == .failed ? 8 : 10)
                    if contacts == .failed {
                        PrefsButtonRow([PrefsButton(AccountFormCopy.tryAgain) { model.perform(.readContacts) }]).padding(.bottom, 10)
                    }
                    }
                    failureLine(facts, .contacts)
                    switch facts.contactChanges {
                    case .offered:
                        AddContactMenu(model: model).disabled(!facts.addsContacts).padding(.bottom, 10)
                    case .managed:
                        PrefsStatusLine(L10n.contactsManaged(server: facts.server)).padding(.bottom, 10)
                    case .unknown:
                        EmptyView()
                    }
                    if let findMe = facts.findMe {
                        FindMeHelp(findMe: findMe)
                    }
                }
            }
            if let password = facts.password {
                PrefsSectionDivider()
                passwordSection(password, line: facts.passwordLine, server: facts.server)
            }
            if facts.signOut || facts.signOutAll || facts.deactivate {
                PrefsSectionDivider()
                departures(facts)
            }
        }
        .sheet(isPresented: Binding(get: { model.passwordSheet != nil }, set: { if !$0 { model.perform(.closePasswordSheet) } })) {
            ChangePasswordSheet(model: model)
        }
        .sheet(isPresented: Binding(get: { model.contactSheet != nil }, set: { if !$0 { model.perform(.closeContactSheet) } })) {
            AddContactSheet(model: model, server: facts.server)
        }
        .sheet(isPresented: Binding(get: { model.photoSheet != nil }, set: { if !$0 { model.perform(.closePhotoSheet) } })) {
            if let draft = model.photoSheet {
                ProfilePhotoSheet(draft: draft) { model.perform($0) }
            }
        }
        .sheet(isPresented: Binding(get: { model.departureSheet != nil }, set: { if !$0 { model.perform(.closeDepartureSheet) } })) {
            AccountDepartureSheet(model: model)
        }
        .sheet(isPresented: Binding(get: { model.upgradeSheet != nil }, set: { if !$0 { model.perform(.closeUpgradeSheet) } })) {
            GuestUpgradeSheet(model: model)
        }
        .sheet(isPresented: Binding(get: { model.findMeSheet != nil }, set: { if !$0 { model.perform(.closeFindMeSheet) } })) {
            FindMeSheet(model: model)
        }
        .sheet(isPresented: Binding(get: { model.termsSheet != nil }, set: { if !$0 { model.perform(.identityServer(.declineTerms)) } })) {
            if let terms = model.termsSheet {
                IdentityTermsSheet(
                    terms: terms, agree: { model.perform(.identityServer(.agreeTerms)) }, decline: { model.perform(.identityServer(.declineTerms)) })
            }
        }
    }

    /// The inline error line under `row` when its last write failed, with Try Again where asking again can help.
    @ViewBuilder private func failureLine(_ facts: AccountFormFacts, _ row: AccountFormRow) -> some View {
        if let failure = facts.failure(of: row) {
            PrefsErrorLine(failure.sentence, retry: failure.retry.map { action in { model.perform(action) } }).padding(.bottom, 10)
        }
    }

    /// Keeps the photo and its recovery in their own row, after the profile identity.
    private func profile(_ facts: AccountFormFacts) -> some View {
        PrefsSection(AccountFormCopy.profile) {
            if facts.nameEditable {
                PrefsFieldRow(
                    AccountFormCopy.name, value: Binding(get: { facts.displayName }, set: { model.perform(.setName($0)) }),
                    width: AccountFormLayout.fields,
                    emptyQuestion: PrefsEmptyQuestion(AccountFormCopy.removeNameQuestion, confirm: AccountFormCopy.removeName)
                )
                .id(facts.failure(of: .name)?.attempt ?? 0)
                failureLine(facts, .name)
            } else {
                PrefsValueRow(AccountFormCopy.name, value: facts.displayName)
                PrefsText(AccountFormCopy.nameManaged(facts.server), role: .prefsHelp, colour: .fixed(.metaText)).padding(.bottom, 10)
            }
            PrefsValueRow(AccountFormCopy.matrixID, value: facts.account.userId.rawValue)
            if !facts.account.isGuest {
                HStack(alignment: .top, spacing: FabricMetric[.space12]) {
                    profilePhoto(model: model, facts: facts, picture: model.photoPicture)
                    VStack(alignment: .leading, spacing: FabricMetric[.space4]) {
                        PrefsText(AccountFormCopy.profilePhoto, role: .prefsBody, colour: .fixed(.bodyText))
                        if facts.photoManaged {
                            PrefsText(AccountFormCopy.photoManaged(facts.server), role: .prefsHelp, colour: .fixed(.metaText))
                        }
                        failureLine(facts, .photo)
                    }
                }
                .padding(.top, FabricMetric[.space8])
            }
        }
    }

    /// The password section, or Manage Account… on an OAuth server; under Change Password…, the result of a change whose
    /// sheet was closed before it ended.
    @ViewBuilder private func passwordSection(_ offer: PasswordOffer, line: PasswordLine?, server: String) -> some View {
        switch offer {
        case .change, .unknown:
            PrefsSection(AccountFormCopy.password) {
                PrefsButtonRow([PrefsButton(AccountFormCopy.changePassword) { model.perform(.changePassword) }]).disabled(offer == .unknown)
                switch line {
                case .changed: PrefsStatusLine(AccountFormCopy.passwordChanged)
                case .failed(let sentence): PrefsErrorLine(sentence)
                case nil: EmptyView()
                }
            }
        case .managed:
            PrefsSection(AccountFormCopy.password) {
                PrefsStatusLine(AccountFormCopy.passwordManaged(server))
            }
        case .accountPage:
            PrefsSection(AccountFormCopy.account) {
                PrefsButtonRow([PrefsButton(AccountFormCopy.manageAccount) { model.perform(.manageAccount) }])
                PrefsText(AccountFormCopy.manageAccountHelp(server), role: .prefsHelp, colour: .fixed(.metaText))
            }
        case .noAccountPage:
            PrefsSection(AccountFormCopy.account) {
                PrefsStatusLine(AccountFormCopy.noAccountPage(server))
            }
        }
    }

    /// Sign Out… (or Remove Guest Account…), Sign Out of All Devices… and Deactivate Account…, stacked.
    private func departures(_ facts: AccountFormFacts) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if facts.signOut {
                Button(facts.account.isGuest ? AccountFormCopy.removeGuest : AccountFormCopy.signOut) { model.perform(.signOut) }.buttonStyle(PrefsButtonStyle()).firstClick(.others)
                    .accessibilityLabel(facts.account.isGuest ? AccountFormCopy.removeGuest : AccountFormCopy.signOut)
                    .disabled(facts.removalBlocked)
                if facts.removalBlocked {
                    PrefsText(GuestCopy.creatingYourAccount, role: .prefsHelp, colour: .fixed(.metaText))
                }
            }
            if facts.signOutAll {
                Button(AccountFormCopy.signOutAll) { model.perform(.signOutAll) }.buttonStyle(PrefsButtonStyle()).firstClick(.others).accessibilityLabel(AccountFormCopy.signOutAll)
            }
            if facts.deactivate {
                Button(AccountFormCopy.deactivate) { model.perform(.deactivate) }.buttonStyle(PrefsButtonStyle()).firstClick(.others).accessibilityLabel(AccountFormCopy.deactivate)
            }
        }
    }
}

/// Account Information's Status field (3.24.2): "Add a status" until one is set. Everyone sees it, so it is saved only on
/// Return or with Save, which appears beside the field with Cancel while the text differs from the server's; Cancel or
/// Escape puts the server's text back, leaving the field keeps the draft, and saving an empty field clears the status.
/// Disabled with its help line while Show when I'm online is off; it takes the focus a destination asks for (Status…).
package struct StatusFieldRow: View {
    /// The stored status message.
    let value: String
    /// Whether Show when I'm online is on.
    let enabled: Bool
    /// The window's navigation, whose focus request the field takes.
    let settings: SettingsModel?
    /// Writes a saved message.
    let commit: (String) -> Void
    /// The text between saves.
    @State private var draft: PrefsFieldDraft
    /// Whether the field has focus, as the field says; set, it asks the field to take the keyboard.
    @State private var focused = false

    /// A field over `value`; `draft` starts it with typed text (renders and window tests).
    package init(value: String, enabled: Bool, settings: SettingsModel?, draft: String? = nil, commit: @escaping (String) -> Void) {
        self.value = value
        self.enabled = enabled
        self.settings = settings
        self.commit = commit
        var start = PrefsFieldDraft(stored: value)
        if let draft {
            start.text = draft
        }
        _draft = State(initialValue: start)
    }

    /// The row.
    package var body: some View {
        LabeledFormRow(
            style: .field, label: PrefsText(AccountFormCopy.status, role: .prefsLabel, colour: .fixed(.bodyText)),
            help: enabled ? nil : PrefsText(AccountFormCopy.statusNeedsOnline, role: .prefsHelp, colour: .fixed(.metaText))
        ) {
            HStack(spacing: PrefsButtonRow.spacing) {
                PrefsTextField(
                    label: AccountFormCopy.status, placeholder: AccountFormCopy.statusPlaceholder, text: $draft.text, focused: $focused, submit: save,
                    exit: { draft.revert() }
                )
                .prefsField(focused: focused)
                .frame(maxWidth: .infinity)
                    .onChange(of: value) { _, newValue in
                        if newValue != draft.stored {
                            draft.storedChanged(to: newValue)
                        }
                    }
                if draft.isEdited && enabled {
                    PrefsDraftButtons(save: save) { draft.revert() }
                }
            }
            .frame(width: PreferencesRows.measure, alignment: .leading)
            .disabled(!enabled)
        }
        .onAppear(perform: takeFocus)
        .onChange(of: settings?.focus) { _, _ in takeFocus() }
    }

    /// Return or Save: writes the typed text when it changed; an empty one clears the status.
    private func save() {
        if case .save = draft.saving(asksWhenEmpty: false), let committed = draft.commit() {
            commit(committed)
        }
    }

    /// Takes the focus a destination asked for (the profile menu's Status…); a disabled field ends the request instead.
    private func takeFocus() {
        if settings?.claimFocus(.statusField, available: enabled) == true {
            focused = true
        }
    }
}

/// The Change Password sheet (3.24.2, [C67]): Current Password (drawn only for an account that signed in with a
/// password; for one that signed in without, the server's own stage asks), New Password with the strength help, Verify
/// Password,
/// "Sign out of your other devices" (off by default), Cancel and Continue, enabled once the fields are filled and New
/// and Verify match; then "Your password was changed." and Done.
package struct ChangePasswordSheet: View {
    /// The form.
    let model: AccountFormModel

    /// The sheet over `model`.
    package init(model: AccountFormModel) {
        self.model = model
    }
    /// Current Password.
    @State private var current = ""
    /// New Password.
    @State private var new = ""
    /// Verify Password.
    @State private var verify = ""
    /// Sign out of your other devices.
    @State private var signOutOthers = false

    /// The sheet.
    package var body: some View {
        let state = model.passwordSheet ?? .editing(newPassword: nil, other: nil)
        let sending = state == .sending
        let close = { model.perform(.closePasswordSheet) }
        let canSubmit = PasswordFormReadiness.canSubmit(
            currentRequired: model.facts.asksCurrentPassword, hasCurrent: !current.isEmpty, hasNew: !new.isEmpty,
            matches: new == verify, pending: sending)
        let commands: [SheetShortcutAction] = if case .changed = state {
            [SheetShortcutAction(SearchCallFileShortcuts.finishPassword, perform: close)]
        } else {
            [
                SheetShortcutAction(SearchCallFileShortcuts.cancelPassword, enabled: !sending, perform: close),
                SheetShortcutAction(SearchCallFileShortcuts.submitPassword, enabled: canSubmit, perform: submit),
                SheetShortcutAction(SearchCallFileShortcuts.signOutOtherDevices, enabled: !sending) { signOutOthers.toggle() },
            ]
        }
        FormSheet(AccountFormCopy.changePasswordTitle, close: close, shortcuts: commands) {
            if case .changed = state {
                PrefsText(AccountFormCopy.passwordChanged, role: .prefsBody, colour: .fixed(.bodyText))
            } else {
                fields(state).disabled(sending)
            }
        } footer: {
            if case .changed = state {
                Button(AccountFormCopy.done) { model.perform(.closePasswordSheet) }.buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
                    .keyboardShortcut(.defaultAction).accessibilityLabel(AccountFormCopy.done)
            } else {
                if sending {
                    SlackSpinner()
                }
                Button(AccountFormCopy.cancel) { model.perform(.closePasswordSheet) }.buttonStyle(PrefsButtonStyle()).fixedSize()
                    .keyboardShortcut(.cancelAction).accessibilityLabel(AccountFormCopy.cancel).disabled(sending)
                Button(AccountFormCopy.continueTitle, action: submit)
                .buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize()
                .keyboardShortcut(.defaultAction).accessibilityLabel(AccountFormCopy.continueTitle)
                .disabled(!canSubmit)
            }
        }
    }

    /// Sends the current form through its normal password change flow.
    private func submit() {
        model.perform(.submitPassword(current: current, new: new, signOutOthers: signOutOthers))
    }

    /// The fields and the checkbox: Current Password only for an account that signed in with a password (3.24.2); without
    /// it, the server's own stage asks the account to prove who it is.
    @ViewBuilder private func fields(_ state: PasswordSheetState) -> some View {
        let differ = !verify.isEmpty && new != verify
        if model.facts.asksCurrentPassword {
            LabeledSheetField(AccountFormCopy.currentPassword, secure: $current, content: .password)
        }
        LabeledSheetField(AccountFormCopy.newPassword, secure: $new, content: .newPassword)
        if case .editing(.some(let weak), _) = state {
            PrefsErrorLine(weak)
        }
        PrefsText(AccountFormCopy.passwordHelp, role: .prefsHelp, colour: .fixed(.metaText))
        LabeledSheetField(AccountFormCopy.verifyPassword, secure: $verify, content: .newPassword)
        if differ {
            PrefsErrorLine(AccountFormCopy.passwordsDiffer)
        }
        PrefsCheckboxRow(AccountFormCopy.signOutOthers, isOn: $signOutOthers, placement: .inline)
        if case .editing(_, .some(let other)) = state {
            PrefsErrorLine(other)
        }
    }
}

/// The Profile section's geometry (3.24.2): the fields run from the leading inset to 16 pt before the 64 pt photo.
nonisolated enum AccountFormLayout {
    /// The fields' width.
    static let fields: CGFloat = 496 - 64 - 16
}

/// Displays the native profile editor and updates it when the account's picture arrives.
@MainActor
private func profilePhoto(model: AccountFormModel, facts: AccountFormFacts, picture: ProfilePhotoPicture?) -> some View {
    let side = ProfilePhotoButton.side
    return NativeFormControl<ProfilePhotoButton>(size: CGSize(width: side, height: side), make: {
        let button = ProfilePhotoButton()
        button.onChoose = { [weak button] in model.choosePhoto(on: button.flatMap { FormKit.window(of: $0) }) }
        button.onRemove = { model.perform(.removePhoto) }
        return button
    }) { button in
        button.show(ProfilePhotoLook(facts: facts, picture: picture))
    }
}

/// The account form's photo look, made from the form's facts.
extension ProfilePhotoLook {
    /// The look of an account form's photo: the picture when it is the facts' photo's, the menu where the server lets
    /// the photo be changed, Remove Photo while there is one, and the upload's state.
    package init(facts: AccountFormFacts, picture: ProfilePhotoPicture?) {
        let shown = picture.flatMap { $0.photo == facts.photo ? $0.image : nil }
        self.init(user: facts.account.userId, picture: shown, editable: facts.photoEditable, hasPhoto: facts.hasPhoto, uploading: facts.photoUploading)
    }
}

/// Server Settings (3.24.4): the server's name, selectable, then the identity server section when the account may use
/// one.
struct ServerSettingsTab: View {
    /// The form.
    let model: AccountFormModel

    /// The tab.
    var body: some View {
        let facts = model.facts
        VStack(alignment: .leading, spacing: 0) {
            PrefsSection(AccountFormCopy.server) {
                PrefsText(facts.server, role: .prefsBody, colour: .fixed(.bodyText)).textSelection(.enabled).padding(.bottom, 10)
            }
            if let identity = facts.identityServer {
                PrefsSectionDivider()
                IdentityServerSection(model: model, facts: identity)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { model.identityServerSheet != nil || model.termsSheet != nil || model.identityServerLeave != nil },
                set: { if !$0 { model.perform(.identityServer(Self.dismissal(of: model))) } })
        ) {
            // The leave question while it is asked, else the identity server's terms (over the Identity Server sheet
            // when its check asked), else the Identity Server sheet.
            if let leave = model.identityServerLeave {
                IdentityServerLeaveSheet(model: model, state: leave)
            } else if let terms = model.termsSheet {
                IdentityTermsSheet(
                    terms: terms, agree: { model.perform(.identityServer(.agreeTerms)) }, decline: { model.perform(.identityServer(.declineTerms)) }
                )
                .id(terms)
            } else {
                IdentityServerSheet(model: model)
            }
        }
    }

    /// What closing the sheet slot means for the sheet it shows: the question stays on the server, the terms are
    /// declined, the address sheet closes.
    static func dismissal(of model: AccountFormModel) -> IdentityServerAction {
        if model.identityServerLeave != nil {
            return .stay
        }
        return model.termsSheet != nil ? .declineTerms : .closeSheet
    }
}

/// The Account pop-up of Notifications and Privacy & Security (3.24, "Rows that belong to one account"): drawn with two
/// or more accounts signed in; choosing an account chooses its row in the pane list too.
struct SettingsAccountPopUp: View {
    /// The window's navigation.
    let model: SettingsModel

    /// The row.
    var body: some View {
        let accounts = model.accounts
        let names = accounts.map { account in
            let name = SettingsCopy.name(of: account)
            let shared = accounts.filter { SettingsCopy.name(of: $0) == name }.count > 1
            return shared ? "\(name) (\(account.userId.rawValue))" : name
        }
        PrefsPopUpRow(
            AccountFormCopy.accountPopUp, items: names,
            selection: Binding(
                get: { accounts.firstIndex { $0.key == model.chosenAccount?.key } ?? 0 },
                set: { index in
                    if accounts.indices.contains(index) {
                        model.chooseAccount(accounts[index].key)
                    }
                }))
    }
}

/// The SwiftUI views of the Settings panes, for the composition: each pane's rows over its model.
@MainActor
package enum SettingsPaneViews {
    /// The Mac's keyboard shortcut preferences.
    package static func keyboardShortcuts() -> AnyView {
        AnyView(ShortcutSettingsView())
    }

    /// Appearance.
    package static func appearance(_ local: SettingsLocalModel, themes: ThemeSettingsModel) -> AnyView {
        AnyView(AppearancePane(model: local, themes: themes))
    }

    /// Messages & Media, with the chosen account's activity section under the Account pop-up when two or more accounts
    /// are signed in. The account stays selectable while its settings open or if the Mac cannot open them.
    package static func messagesAndMedia(_ local: SettingsLocalModel, activity: ActivityLinesSectionChoice, settings: SettingsModel) -> AnyView {
        AnyView(MessagesAndMediaPane(model: local, activity: activity, accountPicker: settings.showsAccountPopUp ? AnyView(SettingsAccountPopUp(model: settings)) : nil))
    }

    /// Accessibility.
    package static func accessibility(_ local: SettingsLocalModel) -> AnyView {
        AnyView(AccessibilityPane(model: local))
    }

    /// Calls.
    package static func calls(_ local: SettingsLocalModel) -> AnyView {
        AnyView(CallsPane(model: local))
    }

    /// Advanced.
    package static func advanced(_ local: SettingsLocalModel, logs: LogExportModel, chooser: any FileChoosing) -> AnyView {
        AnyView(AdvancedPane(model: local, logs: logs, chooser: chooser))
    }

    /// Notifications for the chosen account, with the Account pop-up when two or more accounts are signed in.
    package static func notifications(_ model: NotificationSettingsModel, actions: any BannerActions, settings: SettingsModel) -> AnyView {
        AnyView(NotificationSettingsView(model: model, actions: actions, accountPicker: settings.showsAccountPopUp ? AnyView(SettingsAccountPopUp(model: settings)) : nil))
    }

    /// The notification pane before a snapshot or after a failed first read. The account picker remains available.
    package static func notificationReadState(
        _ state: NotificationPaneReadState, settings: SettingsModel, retry: (() -> Void)? = nil
    ) -> AnyView {
        AnyView(NotificationPaneUnavailable(state: state, accountPicker: settings.showsAccountPopUp ? AnyView(SettingsAccountPopUp(model: settings)) : nil, retry: retry)
            .id(settings.chosenAccount?.key))
    }

    /// Account Information; the Status field takes `settings`' focus request.
    package static func accountInformation(_ form: AccountFormModel, settings: SettingsModel? = nil) -> AnyView {
        AnyView(AccountInformationTab(model: form, settings: settings))
    }

    /// Server Settings.
    package static func serverSettings(_ form: AccountFormModel) -> AnyView {
        AnyView(ServerSettingsTab(model: form))
    }

    /// The question before leaving an identity server, as Server Settings' sheet shows it (renders and window tests).
    package static func identityServerLeave(_ form: AccountFormModel, _ state: IdentityServerLeaveState) -> AnyView {
        AnyView(IdentityServerLeaveSheet(model: form, state: state))
    }

    /// Devices.
    package static func devices(
        _ sessions: SessionsModel, confirm: @escaping PresentSettingsConfirmation = { _, answer in answer(false) },
        signInCode: SignInCodePresentation? = nil, open: @escaping (URL) -> Void
    ) -> AnyView {
        AnyView(SessionsView(model: sessions, open: open, confirm: confirm, signInCode: signInCode))
    }

    /// Storage.
    package static func storage(
        _ storage: StorageSettingsModel, accounts: [StorageAccountFigures],
        remeasure: @escaping (AccountKey) -> Void = { _ in },
        warning: HealthCard? = nil, bannerActions: (any BannerActions)? = nil,
        confirm: @escaping PresentSettingsConfirmation = { _, answer in answer(false) },
        picture: @escaping (AccountKey) -> (MxcUri?, (any RoomAvatarImages)?) = { _ in (nil, nil) }
    ) -> AnyView {
        AnyView(StoragePane(
            model: storage, accounts: accounts, remeasure: remeasure,
            warning: warning, bannerActions: bannerActions, confirm: confirm, picture: picture))
    }

    /// One centred line in place of a pane's account-dependent rows (no account signed in, or a read in progress).
    package static func line(_ text: String) -> AnyView {
        AnyView(PrefsText(text, role: .prefsDescription, colour: .fixed(.prefsDescriptionText)))
    }
}
