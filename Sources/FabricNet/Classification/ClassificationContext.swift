package import FabricAPI

/// The classifier's verdict: a success response to decode, or one classified failure.
package enum Classified: Sendable {
    /// A 2xx answer.
    case success(TransportResponse)
    /// Any other outcome.
    case failure(NetworkFailure)
}
