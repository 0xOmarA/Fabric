internal import Foundation
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricSync
internal import FabricStrings

/// Maps transcript focus and visibility to the shared jump state.
extension TimelineJumpStatus {
    /// The status of a timeline whose focus is `focus` and which shows the rows `shows` says it shows.
    static func of(_ focus: EventFocus, shows: (EventId) -> Bool) -> TimelineJumpStatus {
        switch focus {
        case .none, .placed: .hidden
        case .placing(let event), .waitingForOwner(let event): shows(event) ? .hidden : .loading
        case .notFound: .notFound
        case .forbidden: .forbidden
        case .unavailable, .storeFailed: .failed
        }
    }

    /// The words it shows; none when hidden.
    var text: String? {
        switch self {
        case .hidden: nil
        case .loading: L10n.timelineJumpLoading()
        case .notFound: L10n.timelineJumpNotFound()
        case .forbidden: L10n.timelineJumpForbidden()
        case .failed: L10n.timelineJumpFailed()
        }
    }
}

extension TimelineViewController {
    /// Shows what the transcript says about the linked message it was opened at (`TimelineJumpStatus`).
    func updateJumpStatus(of model: TimelineModel) {
        let shown = Set(displayed.compactMap(\.shownEvent))
        let status = TimelineJumpStatus.of(model.focus) { shown.contains($0) }
        jumpStatus.show(status, text: status.text)
    }

    /// Try Again under a linked message that could not be loaded: asks for it once more.
    @objc func retryJump(_ sender: Any?) {
        model?.retryFocus()
    }
}
