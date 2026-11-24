/// The facts that allow a change-password form to submit, without storing the password values.
nonisolated package enum PasswordFormReadiness {
    /// Requires all visible fields, a matching new password, and no submission in flight.
    package static func canSubmit(currentRequired: Bool, hasCurrent: Bool, hasNew: Bool, matches: Bool, pending: Bool) -> Bool {
        !pending && hasNew && matches && (!currentRequired || hasCurrent)
    }
}
