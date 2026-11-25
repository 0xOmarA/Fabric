package import FabricCore
internal import FabricAPI
internal import FabricPresentation
internal import FabricStrings
package import FabricComponents

/// The subject and recipient the user verifies before submitting a report.
nonisolated package struct ReportSubject: Sendable {
    /// The account's homeserver, which receives the report.
    package let server: ServerName
    /// The subject-specific title of the sheet and its window.
    package let title: String
    /// Who receives the report and what it changes for the subject.
    package let explanation: String
    /// The emitted confirmation names the same receiving server.
    package let sentConfirmation: String
    /// The bounded preview, in a message report only.
    package let message: MessagePreview?
    /// The C67 width for this report's subject.
    package let size: SheetShellSize
    /// What a refusal because the server cannot find the target says: the target and the server named (C-163).
    package let notFound: String

    /// Uses the same target that the report command receives. A missing name uses that target's stable identifier.
    package init(target: ReportTarget, server: ServerName, name: String? = nil, preview: MessagePreview? = nil) {
        self.server = server
        sentConfirmation = "Thanks. Your report was sent to \(server.rawValue)'s administrators."
        let destination = "Your report goes to the administrators of \(server.rawValue)."
        switch target {
        case .event(_, let event):
            title = "Report Message"
            explanation = "\(destination) It doesn't remove the message for others."
            message = preview.flatMap { $0.sender.isEmpty && $0.text.isEmpty ? nil : $0 }
                ?? MessagePreview(sender: "", senderID: "", time: "", text: event.rawValue)
            size = .compact
            notFound = "\(server.rawValue) can't find this message, or you can no longer see it."
        case .room:
            let named = name ?? L10n.roomTitleUnnamed()
            title = "Report “\(named)”"
            explanation = "\(destination) It doesn't remove anything for others."
            message = nil
            size = .report
            notFound = "\(server.rawValue) can't find “\(named)”, or you can no longer see it."
        case .user(let user):
            let name = name ?? user.rawValue
            title = "Report \(name)"
            explanation = "\(destination) It doesn't block \(name)."
            message = nil
            size = .report
            notFound = "\(server.rawValue) can't find \(name)."
        }
    }

    /// What the report form says of `failure`: a target the server cannot find is named with the server, so the refusal
    /// is told apart from a reason it did not take (C-163); any other failure as the room forms say it.
    package func sentence(of failure: RoomAdminFailure) -> String {
        if case .connection(.refused(.notFound)) = failure {
            return notFound
        }
        return RoomAdminCopy.failure(failure)
    }
}
