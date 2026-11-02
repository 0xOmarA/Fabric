package import FabricAPI
internal import FabricCore

/// "Forgot Password?" of the sign-in sheet (EI 1.34, ES 1.4.3): the signed-out password reset over the executor's
/// coordinator, so the sheet reaches it through the same `SignInBackend` it signs in with.
extension SignInFlows {
    /// The reset probe of the sign-in page: whether `homeserver` offers the signed-out reset, and by which media.
    package func probePasswordReset(on homeserver: HomeserverURL, whenOffline: OfflineBehavior) async -> ResetProbeAnswer {
        await PasswordReset(sender: sender).probe(on: homeserver, whenOffline: whenOffline)
    }

    /// Asks the homeserver of `hosts` to send a reset link or code to `contact`.
    package func requestPasswordReset(_ contact: ResetContact, hosts: ValidationHosts) async throws(NetworkFailure)
        -> PasswordResetRequest
    {
        try await PasswordReset(sender: sender).request(contact, hosts: hosts)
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
