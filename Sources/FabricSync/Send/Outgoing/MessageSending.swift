package import FabricWork

/* Declared here, beside the type that conforms, not in FabricPresentation: a conformance of another module's type is
   an extension of it, and every declaration edit in the extending module then recompiles every file that uses the type. */

/// Where the composer's sends go: the account's `SendSubmitter`, which records the echo and durably records the
/// command (DC 12.8).
nonisolated package protocol MessageSending: Sendable {
    /// Records `send`'s echo and its command.
    func submit(_ send: SendRoomEventCommand) async throws(CommandSubmitFailure)
}

/// The account's send submitter serves composers, as commands of the interface.
extension SendSubmitter: MessageSending {
    /// Submits `send` with origin `.ui`.
    nonisolated package func submit(_ send: SendRoomEventCommand) async throws(CommandSubmitFailure) {
        _ = try await submit(send, origin: .ui)
    }
}

