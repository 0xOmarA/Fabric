package import FabricAPI
internal import FabricCore
package import FabricUI

/// The identity session's terms presenter over one surface's terms sheet (DESIGN 3.24.4, 3.17.4; identity-service-api.md
/// "Terms of service"): `decide` shows the missing policies through `show` and waits for Agree or Not Now. A second
/// question while one waits declines the first, and `cancel()` (the surface closed, the feature was cancelled)
/// declines the one that waits, so the identity request that asked never waits on a sheet nobody sees.
///
/// ```swift
/// let terms = IdentityTermsAsk { shown in form.showTermsSheet(shown) }
/// let change = await settings.use(typed, interaction: .user(terms))
/// ```
@MainActor
package final class IdentityTermsAsk: IdentityTermsPresenter {
    /// Shows the terms sheet, or closes it with nil.
    private let show: (IdentityTermsShown?) -> Void
    /// The question that waits, parked as an external wait of the composition's clock (the user's answer).
    private var waiting: TrackedResumer<IdentityTermsDecision, Never>?

    /// A presenter showing its sheet through `show`.
    package init(show: @escaping (IdentityTermsShown?) -> Void) {
        self.show = show
    }

    /// Shows `request` and returns the user's answer.
    nonisolated package func decide(_ request: IdentityTermsRequest) async -> IdentityTermsDecision {
        await ask(request)
    }

    /// Agree or Not Now.
    package func answer(_ decision: IdentityTermsDecision) {
        let waiting = waiting
        self.waiting = nil
        show(nil)
        _ = waiting?.resume(returning: decision)
    }

    /// Declines the question that waits, if any.
    package func cancel() {
        guard waiting != nil else {
            return
        }
        answer(.decline)
    }

    /// Shows the sheet and waits.
    private func ask(_ request: IdentityTermsRequest) async -> IdentityTermsDecision {
        cancel()
        return await ExternalWait.wait(on: "ui.identityTerms") { (resumer: TrackedResumer<IdentityTermsDecision, Never>) in
            waiting = resumer
            show(IdentityTermsShown(request))
        }
    }
}
