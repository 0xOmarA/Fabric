import AppKit

/// Asks the account's questions without its scope.
@MainActor
extension MainWindow {
    /// Warns about a verified contact.
    func warn(_ question: Confirmation) {
        parts.prompts.confirm(question, on: window) { _ in }
        parts.prompts.inform("Ava's identity changed", on: window)
        self.prompts?.chooseReaction(from: [], on: window) { _ in }
        prompts.chooseConversation(from: [], on: window) { _ in }
    }
}
