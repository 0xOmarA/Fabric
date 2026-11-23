internal import FabricAPI
package import FabricAccount
package import FabricPresentation

/// Forgot Password?'s pages in the setup window (DESIGN 3.22.8), one step per page, each headed by the server's tile:
/// the address or number the account has, the email's link or the texted code, the new password, and "Your password
/// was changed." Only what the user typed wrong is a refusal of input; what the server answered about a well-formed
/// address is a weather line.
nonisolated package enum SetupResetPages {
    /// The page of the reset's `state` on `server`, asking for a contact by `media`; `mismatch` marks a Verify
    /// Password that differs.
    package static func page(_ state: PasswordResetState, media: ResetMedia, server: SetupServer, context: SetupContext, mismatch: Bool) -> SetupPage {
        switch state {
        case .askingContact(.notOffered) where context.withdrawnResetServer == server.name:
            return SetupPage(
                header: .serverTile(server), title: SetupCopy.resetTitle,
                parts: [.notice(.weather(SetupCopy.resetNotOffered(server.name), []))],
                footer: SetupFooter(leading: SetupFooterButton(SetupCopy.backButton, action: .back), trailing: nil))
        case .askingContact(let notice):
            return contactPage(media: media, server: server, notice: notice, busy: false, context: context)
        case .requesting:
            return contactPage(media: media, server: server, notice: nil, busy: true, context: context)
        case .followingLink(let session, let notice):
            return codePage(session, server: server, notice: notice, busy: false, context: context)
        case .enteringCode(let session, let notice):
            return codePage(session, server: server, notice: notice, busy: false, context: context)
        case .submittingCode(let session):
            return codePage(session, server: server, notice: nil, busy: true, context: context)
        case .choosingPassword(let session, let notice):
            return passwordPage(session, server: server, notice: notice, busy: false, context: context, mismatch: mismatch)
        case .resetting(let session):
            return passwordPage(session, server: server, notice: nil, busy: true, context: context, mismatch: false)
        case .changed:
            return SetupPage(
                header: .success, title: SetupCopy.passwordChanged,
                footer: SetupFooter(trailing: SetupFooterButton(SetupCopy.signIn, action: .signInAfterReset)))
        }
    }

    /// Step 1: the field `media` allows, with the region pop-up while it reads as a number. Continue stays
    /// pressable over the empty field, as Slack's sign-in button does; pressed there it asks for the address or number
    /// (`SetupContext.unfilled`).
    private static func contactPage(media: ResetMedia, server: SetupServer, notice: PasswordResetNotice?, busy: Bool, context: SetupContext) -> SetupPage {
        let field: SetupField
        let body: String
        switch media {
        case .email:
            field = SetupField(.resetContact, placeholder: SetupCopy.emailAddress)
            body = SetupCopy.resetEmailBody(server.name)
        case .phone:
            field = SetupField(.resetContact, placeholder: SetupCopy.phoneNumber)
            body = SetupCopy.resetPhoneBody(server.name)
        case .emailAndPhone:
            field = SetupField(.resetContact, placeholder: SetupCopy.emailOrPhone)
            body = SetupCopy.resetEitherBody(server.name)
        }
        var parts: [SetupPart] = []
        let readsAsNumber = SignInIdentifier.readsAsNumber(context.values[.resetContact] ?? "")
        if media == .phone {
            parts.append(.regionPopUp(context.region))
        }
        parts.append(.field(field))
        if media == .emailAndPhone, readsAsNumber {
            parts.append(.regionPopUp(context.region))
        }
        if busy {
            parts.append(.notice(.status(SetupCopy.sending)))
        } else if context.unfilled == .resetContact {
            parts.append(.notice(.refusal(media == .phone || (media == .emailAndPhone && readsAsNumber) ? SetupCopy.enterPhone : SetupCopy.enterEmail)))
        } else if let notice = contactNotice(notice, media: media, server: server, readsAsNumber: readsAsNumber) {
            parts.append(.notice(notice))
        }
        return SetupPage(
            header: .serverTile(server), title: SetupCopy.resetTitle, body: .text(SetupCopy.runs(body, emphasising: server.name)), parts: parts,
            footer: SetupPages.footer(busy: busy, primary: SetupFooterButton(SetupCopy.continueButton, action: .requestReset, isEnabled: !busy)), isBusy: busy)
    }

    /// Step 1's notice: what was typed is refused in `inputError`; what the server said is weather. A session that
    /// ended or a code sent to an untrusted server comes back here with its own sentence, never the fallback's.
    private static func contactNotice(_ notice: PasswordResetNotice?, media: ResetMedia, server: SetupServer, readsAsNumber: Bool) -> SetupNotice? {
        let phone = media == .phone || (media == .emailAndPhone && readsAsNumber)
        guard let notice else {
            return nil
        }
        switch notice {
        case .contactEmpty: return .refusal(phone ? SetupCopy.enterPhone : SetupCopy.enterEmail)
        case .countryUnusable: return .weather(AuthCopy.notice(.phoneRegionNeeded), [])
        case .contactNotFound: return .weather(SetupCopy.noAccountWithAddress(server.name), [])
        case .contactRefused: return .weather(phone ? SetupCopy.refusesPhone(server.name) : SetupCopy.refusesEmail(server.name), [])
        case .notOffered: return .weather(SetupCopy.resetNotOffered(server.name), [])
        case .sessionExpired: return .weather(SetupCopy.resetExpired, [])
        case .untrustedServer: return .weather(SetupCopy.resetUntrustedServer(server.name), [])
        case .tooManyAttempts: return .weather(SetupCopy.resetTooManyAttempts(server.name), [])
        case .connection(let connection): return .weather(AuthCopy.connection(connection), [SetupLink(SetupCopy.tryAgain, action: .requestReset)])
        case .followTheLinkFirst, .codeUnusable, .wrongCode, .passwordEmpty, .passwordWeak, .weakPassword, .earlierNoLongerWorks, .answerLost:
            return nil
        }
    }

    /// Step 2: "Check Your Email" with Resend Email, "Enter the Code" with its field and Resend Code, or the text
    /// message's link. A wrong code shakes the field (3.22.12); an empty or overlong code, refused before it is sent,
    /// does not.
    private static func codePage(_ session: PasswordResetSession, server: SetupServer, notice: PasswordResetNotice?, busy: Bool, context: SetupContext) -> SetupPage {
        let address: String
        let isPhone: Bool
        switch session.contact {
        case .email(let email):
            address = email
            isPhone = false
        case .phone(let number):
            address = number.number
            isPhone = true
        }
        let typesCode = session.proof == .enterCode
        var parts: [SetupPart] = []
        let title: String
        let body: String
        if typesCode {
            title = SetupCopy.enterTheCode
            body = SetupCopy.sentCode(server.name, to: address)
            parts.append(.field(SetupField(.code, placeholder: SetupCopy.codePlaceholder, kind: .code)))
            if notice == .wrongCode {
                parts.append(.notice(.refusal(SetupCopy.wrongCode)))
            } else if case .codeUnusable(let problem)? = notice {
                parts.append(.notice(.refusal(AuthCopy.validationCodeProblem(problem))))
            }
            parts.append(.trailingLink(SetupLink(SetupCopy.resendCode, action: .resend, isEnabled: !busy)))
        } else if isPhone {
            title = SetupCopy.checkMessagesTitle
            body = SetupCopy.sentText(server.name, to: address)
        } else {
            title = SetupCopy.checkEmail
            body = SetupCopy.sentLink(server.name, to: address)
            parts.append(.centredLink(SetupLink(SetupCopy.resendEmail, action: .resend, isEnabled: !busy)))
        }
        if busy {
            parts.append(.notice(.status(SetupCopy.checkingCode)))
        } else if let notice, let sentence = codeNotice(notice, session: session, server: server) {
            parts.append(.notice(.weather(sentence, [])))
        }
        return SetupPage(
            header: .serverTile(server), title: title, body: .text(SetupCopy.runs(body, emphasising: address)), parts: parts,
            footer: SetupPages.footer(busy: busy, primary: SetupFooterButton(SetupCopy.continueButton, action: .submitResetCode, isEnabled: !busy)), isBusy: busy,
            refusalShakes: typesCode && notice == .wrongCode)
    }

    /// A step 2 notice the server gave about a well-formed code or session, as a weather sentence; none for the
    /// refusals of what was typed, which the field draws.
    private static func codeNotice(_ notice: PasswordResetNotice, session: PasswordResetSession, server: SetupServer) -> String? {
        switch notice {
        case .sessionExpired: SetupCopy.resetSessionExpired
        case .tooManyAttempts: SetupCopy.resetTooManyAttempts(server.name)
        case .connection(let connection): AuthCopy.connection(connection)
        case .untrustedServer: SetupCopy.resetUntrustedServer(server.name)
        case .notOffered: SetupCopy.resetNotOffered(server.name)
        case .contactNotFound: SetupCopy.noAccountWithAddress(server.name)
        case .earlierNoLongerWorks: session.proof == .enterCode ? SetupCopy.earlierCodeNoLongerWorks : SetupCopy.earlierLinkNoLongerWorks(session.contact)
        case .wrongCode, .codeUnusable, .followTheLinkFirst, .contactEmpty, .countryUnusable, .contactRefused, .passwordEmpty, .passwordWeak, .weakPassword,
            .answerLost:
            nil
        }
    }

    /// Step 3: the new password pair with its help line, and "Sign out of your other devices", on by default. Continue
    /// stays pressable; over an empty new password the reset refuses it under that field. Continue before the link was
    /// opened leaves the page with "Open the link in the email first." under it, a weather line.
    private static func passwordPage(
        _ session: PasswordResetSession, server: SetupServer, notice: PasswordResetNotice?, busy: Bool, context: SetupContext, mismatch: Bool
    ) -> SetupPage {
        var parts: [SetupPart] = [.field(SetupField(.newPassword, placeholder: SetupCopy.newPasswordPlaceholder, kind: .secure))]
        switch notice {
        case .passwordEmpty?: parts.append(.notice(.refusal(SetupCopy.enterNewPassword)))
        case .passwordWeak(let shortfall)?: parts.append(.notice(.refusal(SetupCopy.unmet(shortfall))))
        case .weakPassword?: parts.append(.notice(.refusal(SetupCopy.weakPassword(server.name))))
        default: parts.append(.line(SetupLine(SetupCopy.passwordHelp, alignment: .leading)))
        }
        parts.append(.field(SetupField(.verifyPassword, placeholder: SetupCopy.verifyPasswordPlaceholder, kind: .secure)))
        if mismatch {
            parts.append(.notice(.refusal(SetupCopy.passwordsDiffer)))
        }
        parts.append(.checkbox(SetupCheckbox(SetupCopy.signOutOthers, isOn: context.signsOutOtherDevices)))
        if context.signsOutOtherDevices {
            parts.append(.line(SetupLine(SetupCopy.signOutOthersLosesKeys, alignment: .leading)))
        }
        if busy {
            parts.append(.notice(.status(SetupCopy.changingPassword)))
        } else if case .connection(let connection)? = notice {
            parts.append(.notice(.weather(AuthCopy.connection(connection), [])))
        } else if notice == .answerLost {
            parts.append(.notice(.weather(SetupCopy.resetAnswerLost, [SetupLink(SetupCopy.signInWithNewPassword, action: .signInAfterReset)])))
        } else if notice == .followTheLinkFirst {
            let sentence: String =
                switch session.contact {
                case .email: SetupCopy.openLinkFirst
                case .phone: SetupCopy.openTextLinkFirst
                }
            parts.append(.notice(.weather(sentence, [])))
        }
        return SetupPage(
            header: .serverTile(server), title: SetupCopy.newPasswordTitle, parts: parts,
            footer: SetupPages.footer(busy: busy, primary: SetupFooterButton(SetupCopy.continueButton, action: .resetPassword, isEnabled: !busy)), isBusy: busy)
    }
}
