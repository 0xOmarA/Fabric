internal import FabricComponents
package import FabricMedia
package import FabricPresentation

/// One page of the setup window (DESIGN 3.22.2, 3.23): the header, the kicker, the title, the body, the parts of the
/// column top to bottom and the footer. A page is a value worked out from the window's models (`SetupPages`), so
/// every state of sign-in, registration and first run is a page the tests enumerate, compare and render, and the view
/// (`SetupPageView`) draws exactly what the value holds.
///
/// ```swift
/// let page = SetupPages.page(for: inputs)
/// pageView.show(page)
/// ```
nonisolated package struct SetupPage: Sendable, Equatable {
    /// How the column is laid out: Slack's centred sign-in page, or Slack's onboarding step (first run).
    package let layout: SetupLayout
    /// The header over the title.
    package let header: SetupHeader
    /// "Step 1 of 3" over the title on a first-run page of an account that gets two or more of them (3.23).
    package let kicker: String?
    /// The title, also the window's title for the Window menu and VoiceOver (3.22.1, 3.22.14).
    package let title: String
    /// The body under the title, when the page has one.
    package let body: SetupBody?
    /// The column's parts, top to bottom.
    package let parts: [SetupPart]
    /// The text that measures a stable notice slot under the active fields.
    package let reservedStatusLine: String?
    /// The footer's buttons.
    package let footer: SetupFooter
    /// Whether a request the page sent is running: inputs and method buttons are disabled (3.22.2's busy state).
    package let isBusy: Bool
    /// Whether the refused field shakes as its refusal appears (3.22.12, 3.22.13): only the server's verdict on a
    /// password or a texted code, a wrong one; never a field Continue found empty or a code refused before it was sent.
    package let refusalShakes: Bool

    /// A page of these parts.
    package init(
        layout: SetupLayout = .centred, header: SetupHeader, kicker: String? = nil, title: String, body: SetupBody? = nil, parts: [SetupPart] = [],
        footer: SetupFooter, isBusy: Bool = false, refusalShakes: Bool = false, reservedStatusLine: String? = nil
    ) {
        self.layout = layout
        self.header = header
        self.kicker = kicker
        self.title = title
        self.body = body
        self.parts = parts
        self.footer = footer
        self.isBusy = isBusy
        self.refusalShakes = refusalShakes
        self.reservedStatusLine = reservedStatusLine
    }

    /// The page's notice, when it shows one.
    package var notice: SetupNotice? {
        parts.lazy.compactMap { part -> SetupNotice? in
            if case .notice(let notice) = part {
                return notice
            }
            return nil
        }.first
    }

    /// The field a refusal of input concerns: the last field above the refusal, which the notice sits under (3.22.2).
    /// Its text is selected when the refusal appears, so the user types it again (3.22.13).
    package var refusedField: SetupFieldID? {
        guard let index = parts.firstIndex(where: { if case .notice(.refusal) = $0 { true } else { false } }) else {
            return nil
        }
        return parts[..<index].reversed().lazy.compactMap { part -> SetupFieldID? in
            if case .field(let field) = part {
                return field.id
            }
            return nil
        }.first
    }

    /// Whether the page draws anything in `inputError` (3.22.13): only a refusal of what the user typed does.
    package var marksInputError: Bool {
        notice?.isRefusalOfInput ?? false
    }

    /// The method buttons, in order.
    package var methods: [SetupMethod] {
        parts.compactMap { part in
            if case .method(let method) = part {
                return method
            }
            return nil
        }
    }

    /// The fields, in order.
    package var fields: [SetupField] {
        parts.compactMap { part in
            if case .field(let field) = part {
                return field
            }
            return nil
        }
    }
}

/// How a page's column is laid out (3.22.1, 3.23).
nonisolated package enum SetupLayout: Sendable, Equatable {
    /// Slack's sign-in page (`states/001`, `states/002`): the header, the title and the parts centred in a 400 pt column,
    /// the primary under the fields and the leading button centred at the column's foot.
    case centred
    /// Slack's onboarding step (`states/012`, gallery `02-desktop-onboarding/04` and `05`, `06-guided-tutorial/01`): no
    /// header; the kicker, the title and the lead at the column's leading edge; the buttons on one row at the leading
    /// edge, the primary first and the leading button ("Skip this step") last.
    case step
    /// The sheet of an operation in Settings (V1N-2), drawn as every other Settings sheet: no header, the sheet's 22 pt
    /// title and 13 pt body at the leading edge, and Cancel and a compact primary on one row at the trailing edge.
    case sheet
}

/// What a page shows over its title (3.22.2): the app icon on step 1, the server's tile on every later page about a
/// server, the reset's success mark, or nothing (first run's steps, as Slack's onboarding steps have no mark).
nonisolated package enum SetupHeader: Sendable, Equatable {
    /// The app icon at 64 pt (`NSApp.applicationIconImage`).
    case appIcon
    /// The server's tile at 48 pt: the rail's account tile scaled, reading the server's name for VoiceOver.
    case serverTile(SetupServer)
    /// `checkmark.circle.fill` at 48 pt in `primaryGreen`: the reset's "Your password was changed." (3.22.8).
    case success
    /// No header: a first-run step (3.23).
    case none
}

/// The server a page concerns: its name as the user knows it and the initial its tile draws.
nonisolated package struct SetupServer: Sendable, Equatable {
    /// The name the pages write ("example.org").
    package let name: String
    /// The tile's letter: the name's first letter, upper-cased.
    package let initial: String

    /// The server named `name`.
    package init(name: String) {
        self.name = name
        initial = name.first.map { String($0).uppercased() } ?? "?"
    }
}

/// A page's body (3.22.2): 13 pt `metaText`, centred, with the server name, address or number the user typed in
/// Semibold `labelColor`; or, on an insecure local server's method page, the warning line in its place.
nonisolated package enum SetupBody: Sendable, Equatable {
    /// The sentence, in runs.
    case text([SetupRun])
    /// The account-specific body, with room for the complete Matrix ID.
    case accountDetails([SetupRun])
    /// The outline triangle in `bannerWarningGlyph` and the insecure-connection sentence in 13 pt `metaText`.
    case insecureWarning(String)

    /// A body of plain text alone.
    package static func plain(_ text: String) -> SetupBody {
        .text([SetupRun(text)])
    }

    /// The body's words.
    package var words: String {
        switch self {
        case .text(let runs), .accountDetails(let runs): runs.map(\.text).joined()
        case .insecureWarning(let text): text
        }
    }

    /// Long Matrix IDs may fill additional lines in the sign-in sheet.
    var lineLimit: Int {
        if case .accountDetails = self {
            return 0
        }
        return SetupTextMetrics.bodyLineLimit
    }
}

/// One run of a body: plain or emphasised (Semibold `labelColor`).
nonisolated package struct SetupRun: Sendable, Equatable {
    /// The words.
    package let text: String
    /// Whether the run is something the user typed or the server's name, which the body emphasises.
    package let isEmphasised: Bool

    /// A run.
    package init(_ text: String, emphasised: Bool = false) {
        self.text = text
        isEmphasised = emphasised
    }
}

/// One part of a page's column (3.22.2), each present only where its page says.
nonisolated package enum SetupPart: Sendable, Equatable {
    /// A text field at `.extraLarge`, the column's width.
    case field(SetupField)
    /// The region pop-up under a field that reads as a phone number (3.22.5), with the selected region.
    case regionPopUp(PhoneRegion?)
    /// A 13 pt link button right-aligned 6 pt under the part above (Forgot Password?, Resend Code).
    case trailingLink(SetupLink)
    /// A 13 pt link button centred 12 pt under the body (Resend Email).
    case centredLink(SetupLink)
    /// The "or" divider between the password fields and the browser buttons.
    case divider
    /// A method button.
    case method(SetupMethod)
    /// "New to example.org? Create Account…", centred 20 pt under the last method.
    case createAccount(SetupLink, leadIn: String)
    /// The uncommon ways in: the "Other Sign-In Options" pull-down with two items.
    case otherOptions([SetupLink])
    /// The uncommon way in when it is alone: one centred 13 pt link button in the pull-down's place.
    case otherOption(SetupLink)
    /// A 13 pt `metaText` line under the part above: a probe line, a help line or the reset contact line.
    case line(SetupLine)
    /// The notice slot.
    case notice(SetupNotice)
    /// The device grant's QR code of the first value: 200 pt in a 224 pt white rounded square; VoiceOver names the address
    /// of the second, where the code is typed.
    case qrCode(String, address: String)
    /// The device grant's code in 28 pt Semibold monospaced digits.
    case grantCode(String)
    /// Slack's spinner (`SetupSpinner`) at 16 pt under the title ("Setting up your account…").
    case spinner
    /// A terms row: the checkbox "I agree to the" and the policy's name as a link.
    case agreement(SetupAgreement)
    /// A checkbox ("Sign out of your other devices").
    case checkbox(SetupCheckbox)
    /// The recovery key in groups of four, with Copy and Save to File… under it (3.14, first run's Keep Your Messages
    /// Safe).
    case recoveryKey(String)
}

/// A text field of a page.
nonisolated package struct SetupField: Sendable, Equatable {
    /// Which field it is, for the window's typed values and focus.
    package let id: SetupFieldID
    /// The placeholder, which is also the field's accessibility label.
    package let placeholder: String
    /// How the field takes text.
    package let kind: SetupFieldKind
    /// The text drawn straight after what the field holds or its placeholder, in Bold (":example.org" on the Create
    /// Account page, as Slack's ".slack.com", `states/004`).
    package let suffix: String?
    /// The most characters a secure field takes (`AccessibleSecureField.entryLimit`); nil takes any length. A larger
    /// entry never reaches the field and is reported to the page (`SetupPageView.onRefused`).
    package let limit: Int?

    /// A field.
    package init(_ id: SetupFieldID, placeholder: String, kind: SetupFieldKind = .text, suffix: String? = nil, limit: Int? = nil) {
        self.id = id
        self.limit = limit
        self.placeholder = placeholder
        self.kind = kind
        self.suffix = suffix
    }
}

/// The fields of the setup window, each with its own typed value.
nonisolated package enum SetupFieldID: String, Sendable, Hashable, CaseIterable {
    /// Step 1's Matrix ID or server address.
    case server
    /// The method page's account field (a Matrix ID, email address or phone number).
    case account
    /// The password.
    case password
    /// Use a Sign-In Code…'s code.
    case signInCode
    /// The guest page's optional name.
    case guestName
    /// The Create Account page's user name.
    case userName
    /// A new password.
    case newPassword
    /// The new password again.
    case verifyPassword
    /// The reset page's email address or phone number.
    case resetContact
    /// A code from a text message.
    case code
    /// The recovery key's last group, typed back on Keep Your Messages Safe.
    case lastGroup
    /// The recovery key or passphrase typed on first run's recovery key page.
    case recoveryKey
    /// The registration token an interactive-authentication stage asks for (3.22.12).
    case registrationToken
    /// The email address an interactive-authentication stage validates.
    case emailAddress
    /// The phone number an interactive-authentication stage validates, dialled from the region pop-up's country.
    case phoneNumber
}

/// How a field takes text (3.22.2).
nonisolated package enum SetupFieldKind: Sendable, Equatable {
    /// `NSTextField`, the system's font.
    case text
    /// `NSSecureTextField`.
    case secure
    /// `NSTextField` with its text in `recoveryKey` (15 pt monospaced), centred.
    case code
}

/// A link button or menu item of a page.
nonisolated package struct SetupLink: Sendable, Equatable {
    /// The title.
    package let title: String
    /// What it does.
    package let action: SetupAction
    /// Whether it can be clicked: a link gated by a probe that has not answered is drawn disabled (3.22.5).
    package let isEnabled: Bool
    /// The VoiceOver hint ("Checking with example.org…" for a waiting link; "New to example.org?" for Create
    /// Account…).
    package let hint: String?

    /// A link.
    package init(_ title: String, action: SetupAction, isEnabled: Bool = true, hint: String? = nil) {
        self.title = title
        self.action = action
        self.isEnabled = isEnabled
        self.hint = hint
    }
}

/// A method button (3.22.2): outlined, or the prominent form where a page offers one browser method and nothing else.
nonisolated package struct SetupMethod: Sendable, Equatable {
    /// The label.
    package let title: String
    /// The image before the label, when the method has one.
    package let image: SetupMethodImage
    /// Outlined or prominent.
    package let style: SetupMethodStyle
    /// What it does.
    package let action: SetupAction

    /// A method button.
    package init(_ title: String, image: SetupMethodImage = .none, style: SetupMethodStyle = .outlined, action: SetupAction) {
        self.title = title
        self.image = image
        self.style = style
        self.action = action
    }
}

/// The image a method button draws at 16 pt before its label.
nonisolated package enum SetupMethodImage: Sendable, Equatable {
    /// No image.
    case none
    /// The server's tile at 16 pt (radius 4): "Continue with example.org".
    case serverTile(SetupServer)
    /// A symbol: `qrcode` for Sign In with Another Device…, the first-run methods' symbols.
    case symbol(SymbolName)
    /// An identity provider's own picture, fetched from the server.
    case picture(DecodedImage)
}

/// The two forms of a method button.
nonisolated package enum SetupMethodStyle: Sendable, Equatable {
    /// 8 pt radius, 1 pt `controlEdge`, `cardBackground` fill.
    case outlined
    /// Filled `primaryGreen`, its label in `onPrimary`.
    case prominent
}

/// A 13 pt `metaText` line and where it aligns.
nonisolated package struct SetupLine: Sendable, Equatable {
    /// The words.
    package let text: String
    /// The alignment, the same as the link it belongs to.
    package let alignment: SetupAlignment

    /// A line.
    package init(_ text: String, alignment: SetupAlignment) {
        self.text = text
        self.alignment = alignment
    }
}

/// Where a line or link sits in the column.
nonisolated package enum SetupAlignment: Sendable, Equatable {
    /// Centred.
    case centre
    /// At the trailing edge.
    case trailing
    /// At the leading edge.
    case leading
}

/// The notice slot's one notice (3.22.2): a status line, a refusal of input, a weather line or an inline callout.
nonisolated package enum SetupNotice: Sendable, Equatable {
    /// Slack's 12 pt spinner (`SetupSpinner`) and the words in `metaText` ("Looking up example.org…"); the words alone
    /// while the page's primary carries the spinner.
    case status(String)
    /// The outline triangle and the sentence, both in `inputError`: what the user typed was refused.
    case refusal(String)
    /// A weather line (3.21.1): server, network or limit trouble in grey, with its links.
    case weather(String, [SetupLink])
    /// A compact warning banner with its buttons on a row under it (`confirmingServer`).
    case callout(String, [SetupLink])
    /// Something finished: the words in `metaText`, with no spinner ("Saved to Fabric Recovery Key.txt.").
    case done(String)

    /// Whether this is a refusal of input, the only notice drawn in `inputError` (3.22.13, rubric 3.22.b).
    package var isRefusalOfInput: Bool {
        if case .refusal = self {
            return true
        }
        return false
    }

    /// The sentence.
    package var sentence: String {
        switch self {
        case .status(let text), .refusal(let text), .weather(let text, _), .callout(let text, _), .done(let text): text
        }
    }
}

/// A terms row (3.22.12).
nonisolated package struct SetupAgreement: Sendable, Equatable {
    /// The policy's name, the link's title.
    package let policyName: String
    /// The page the link opens.
    package let url: String
    /// Whether the box is ticked.
    package let isAgreed: Bool
    /// The policy's position, which the box's action names.
    package let index: Int

    /// A row.
    package init(policyName: String, url: String, isAgreed: Bool, index: Int) {
        self.policyName = policyName
        self.url = url
        self.isAgreed = isAgreed
        self.index = index
    }
}

/// A checkbox of a page.
nonisolated package struct SetupCheckbox: Sendable, Equatable {
    /// The title.
    package let title: String
    /// Whether it is ticked.
    package let isOn: Bool
    /// What clicking it does.
    package let action: SetupAction

    /// A checkbox.
    package init(_ title: String, isOn: Bool, action: SetupAction = .toggleSignOutOthers) {
        self.title = title
        self.isOn = isOn
        self.action = action
    }
}

/// The footer (3.22.1): a 64 pt bar under a hairline, drawn on every page, empty where a page has no button.
nonisolated package struct SetupFooter: Sendable, Equatable {
    /// The leading button: the outlined secondary that Escape presses (Back, Cancel, Skip for Now, Later, Not Now).
    package let leading: SetupFooterButton?
    /// The trailing button: the aubergine primary, the window's default button that Return presses.
    package let trailing: SetupFooterButton?

    /// A footer.
    package init(leading: SetupFooterButton? = nil, trailing: SetupFooterButton? = nil) {
        self.leading = leading
        self.trailing = trailing
    }

    /// The footer with no button.
    package static let empty = SetupFooter()
}

/// One footer button.
nonisolated package struct SetupFooterButton: Sendable, Equatable {
    /// The title.
    package let title: String
    /// What it does.
    package let action: SetupAction
    /// Whether it can be pressed now.
    package let isEnabled: Bool
    /// Whether the request it sent is running: the primary keeps Slack's aubergine and draws Slack's spinner in place
    /// of its title, as Slack's sign-in button does while it signs in (DESIGN 3.22.2's busy state).
    package let isRunning: Bool

    /// A button.
    package init(_ title: String, action: SetupAction, isEnabled: Bool = true, isRunning: Bool = false) {
        self.title = title
        self.action = action
        self.isEnabled = isEnabled
        self.isRunning = isRunning
    }

    /// The same button with its request running, so it cannot be pressed again.
    package func running() -> SetupFooterButton {
        SetupFooterButton(title, action: action, isEnabled: false, isRunning: true)
    }
}

/// What a control of the setup window does; `SetupFlowModel.perform(_:)` carries it out.
nonisolated package enum SetupAction: Sendable, Equatable {
    /// Step 1's Continue: look the server up.
    case submitServer
    /// The `confirmingServer` callout's Use Anyway.
    case useServerAnyway
    /// The callout's Change, or Back to step 1.
    case changeServer
    /// Sign in with the password method.
    case signInWithPassword
    /// "Continue with example.org" by OAuth 2.0.
    case continueWithOAuth
    /// A single sign-on choice: an identity provider or the server's own page.
    case singleSignOn(SingleSignOnChoice)
    /// Sign In with Another Device… (the device grant).
    case signInWithAnotherDevice
    /// Forgot Password?.
    case forgotPassword
    /// Create Account… by the route the server's options give.
    case createAccount
    /// Use a Sign-In Code…: its page.
    case openSignInCode
    /// The sign-in code page's Continue.
    case submitSignInCode
    /// Continue as Guest…: its page.
    case openGuest
    /// The guest page's Continue.
    case continueAsGuest
    /// The Create Account page's Continue.
    case register
    /// Back to the page before.
    case back
    /// Stop the request that runs, or close the window opened by Add Account….
    case cancel
    /// Send the same request again.
    case tryAgain
    /// The region pop-up's choice: the country a typed number is dialled from.
    case chooseRegion(PhoneRegion)
    /// Open the server's information page in the default browser (`M_USER_LIMIT_EXCEEDED`'s `info_uri`).
    case learnMore(String)
    /// Forgot Password?'s step 1 Continue: send the email or text.
    case requestReset
    /// Forgot Password?'s step 2 Continue: the code was typed or the link followed.
    case submitResetCode
    /// Forgot Password?'s step 3 Continue: change the password.
    case resetPassword
    /// Resend Email or Resend Code.
    case resend
    /// "Sign out of your other devices".
    case toggleSignOutOthers
    /// "Your password was changed."'s Sign In: back to the method page.
    case signInAfterReset
    /// First run: skip the page.
    case skipStep
    /// First run, Verify This Mac: use another device.
    case verifyWithAnotherDevice
    /// First run, Verify This Mac: use the recovery key.
    case verifyWithRecoveryKey
    /// First run, Keep Your Messages Safe: copy the key.
    case copyRecoveryKey
    /// First run, Keep Your Messages Safe: save the key to a file.
    case saveRecoveryKey
    /// First run, Keep Your Messages Safe: the key was saved.
    case keyWasSaved
    /// First run, the recovery key page: verify this Mac with what was typed.
    case submitRecoveryKey
    /// First run, Keep Your Messages Safe: make the recovery key and show it.
    case makeRecoveryKey
    /// First run, Get Notified: ask macOS for permission.
    case turnOnNotifications
    /// First run, the Login Items step: register the background item.
    case allowBackgroundItem
    /// First run's Done: close the window and bring the main window forward.
    case finish
    /// An interactive-authentication stage's primary (3.22.12): answer the stage with what the page holds.
    case submitStage
    /// A terms row's checkbox: tick or untick the policy at this position.
    case toggleAgreement(Int)
}

extension SetupAction {
    /// Stable shortcut identity. Dynamic controls resolve to the similarly named action for the currently focused choice.
    var shortcutID: String {
        switch self {
        case .submitServer: "setup.submitServer"
        case .useServerAnyway: "setup.useServerAnyway"
        case .changeServer: "setup.changeServer"
        case .signInWithPassword: "setup.signInWithPassword"
        case .continueWithOAuth: "setup.continueWithOAuth"
        case .singleSignOn: "setup.singleSignOn"
        case .signInWithAnotherDevice: "setup.signInWithAnotherDevice"
        case .forgotPassword: "setup.forgotPassword"
        case .createAccount: "setup.createAccount"
        case .openSignInCode: "setup.openSignInCode"
        case .submitSignInCode: "setup.submitSignInCode"
        case .openGuest: "setup.openGuest"
        case .continueAsGuest: "setup.continueAsGuest"
        case .register: "setup.register"
        case .back: "setup.back"
        case .cancel: "setup.cancel"
        case .tryAgain: "setup.tryAgain"
        case .chooseRegion: "setup.chooseRegion"
        case .learnMore: "setup.learnMore"
        case .requestReset: "setup.requestReset"
        case .submitResetCode: "setup.submitResetCode"
        case .resetPassword: "setup.resetPassword"
        case .resend: "setup.resend"
        case .toggleSignOutOthers: "setup.toggleSignOutOthers"
        case .signInAfterReset: "setup.signInAfterReset"
        case .skipStep: "setup.skipStep"
        case .verifyWithAnotherDevice: "setup.verifyWithAnotherDevice"
        case .verifyWithRecoveryKey: "setup.verifyWithRecoveryKey"
        case .copyRecoveryKey: "setup.copyRecoveryKey"
        case .saveRecoveryKey: "setup.saveRecoveryKey"
        case .keyWasSaved: "setup.keyWasSaved"
        case .submitRecoveryKey: "setup.submitRecoveryKey"
        case .makeRecoveryKey: "setup.makeRecoveryKey"
        case .turnOnNotifications: "setup.turnOnNotifications"
        case .allowBackgroundItem: "setup.allowBackgroundItem"
        case .finish: "setup.finish"
        case .submitStage: "setup.submitStage"
        case .toggleAgreement: "setup.toggleAgreement"
        }
    }
}


extension SetupPart {
    /// A temporary device sign-in grant which owns its displayed QR code.
    var isDeviceCode: Bool {
        if case .qrCode = self { true } else { false }
    }
}
