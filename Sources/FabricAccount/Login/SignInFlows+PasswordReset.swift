package import FabricAPI
internal import FabricCore

/// "Forgot Password?" of the sign-in sheet (EI 1.34, ES 1.4.3): the signed-out password reset over the executor's
/// coordinator, so the sheet reaches it through the same `SignInBackend` it signs in with.
extension SignInFlows {
    /// Asks the homeserver of `hosts` to send a reset link or code to `contact`, with the client secret and attempt `send`.
    package func requestPasswordReset(_ contact: ResetContact, hosts: ValidationHosts, send: ResetSend) async throws(NetworkFailure)
        -> PasswordResetRequest
    {
        try await PasswordReset(sender: sender).request(contact, hosts: hosts, send: send)
    }

    /// Asks for another message of `session`, keeping its validation session.
    package func resendPasswordReset(_ session: PasswordResetSession) async throws(NetworkFailure) -> PasswordResetRequest {
        try await PasswordReset(sender: sender).resend(session)
    }

    /// Submits the code the user typed for `session`.
    package func submitPasswordResetCode(_ code: ValidationCode, for session: PasswordResetSession) async throws(NetworkFailure)
        -> TokenSubmission
    {
        try await PasswordReset(sender: sender).submit(code: code, for: session)
    }

    /// Sets the new password, which passed the strength rule, of the account `session` validated; nothing is signed in.
    package func resetPassword(_ session: PasswordResetSession, to newPassword: StrongPassword, otherSessions: OtherSessions)
        async throws(NetworkFailure) -> PasswordResetOutcome
    {
        try await PasswordReset(sender: sender).reset(session, to: newPassword, otherSessions: otherSessions)
    }
}
