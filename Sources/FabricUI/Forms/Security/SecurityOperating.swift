package import FabricAccount
package import FabricCore

/// What the security pane needs from EI's identity, backup, key-transfer and verification operations (ES 1.8.11, EI
/// 1.34): run one action to its end.
///
/// The app role conforms by submitting the action's command, following its intent, answering a parked
/// user-interactive-authentication prompt through `responder` (the sheet) and mapping the operation's end to a
/// `SecurityResult`. An implementation never returns without a result and never leaves a prompt unanswered;
/// the model still bounds the wait with the action's deadline, because an operation whose server never answers has
/// no end of its own.
///
/// ```swift
/// let result = await gateway.perform(.enableBackup, consent: nil, responder: stages)
/// ```
nonisolated package protocol SecurityOperating: Sendable {
    /// Runs `action` and returns how it ended. `consent` is present exactly for the actions that delete something
    /// on the server (`resetBackup`).
    func perform(_ action: SecurityAction, consent: DestructiveConsent?, responder: any UIAResponder) async -> SecurityResult
}
