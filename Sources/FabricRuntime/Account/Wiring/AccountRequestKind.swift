package import FabricAPI

/// What a suspension refuses or lets through, told apart as finely as a request names it: the spec operation and the
/// path's parameters other than a transaction ID (client-server API "Account suspension"; CR-W0-17, CR-W0-18).
///
/// The spec leaves to the server which actions a suspended user may still take, and allows a general endpoint to
/// answer differently by its path: `/send/m.room.redaction` may go through while `/send/m.room.message` is refused,
/// and a send into the room the server's administrators talk to the user in may go through while the same send into
/// any other room is refused. So only a later success of the very request the server refused, the room, event type,
/// target event or user included, proves the suspension lifted. The transaction ID is left out because every attempt
/// of a new send carries a new one, while it changes nothing about what the server allows.
///
/// ```swift
/// let kind = AccountRequestKind(of: SendMessage(roomId: room, eventType: type, txnId: txn, content: content))
/// ```
package struct AccountRequestKind: Sendable, Hashable {
    /// The spec operation.
    package let operation: OperationID
    /// The path's parameter values in path order, without a transaction ID; empty for a request at an absolute address.
    package let parameters: [String]

    /// The kind of `endpoint`.
    package init<E: Endpoint>(of endpoint: E) {
        operation = E.operation
        switch endpoint.location {
        case .path(let path):
            parameters = Self.parameters(of: path, template: (endpoint as? any SpecEndpoint).map { Self.template(of: $0) } ?? [])
        case .absolute:
            parameters = []
        }
    }

    /// The kind of a media download: its operation and every parameter of its path. A download never carries a
    /// transaction ID, and `MediaDownload` keeps the path without its template.
    package init(of download: MediaDownload) {
        operation = download.operation
        parameters = Self.parameters(of: download.path, template: [])
    }

    /// The template's segments of a spec endpoint, which name each path parameter.
    private static func template<S: SpecEndpoint>(of endpoint: S) -> [Substring] {
        S.pathTemplate.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map { $0 }
    }

    /// The parameter values of `path` whose template segment, at the same position, is not the transaction ID; a
    /// path whose segments do not line up with `template` keeps every parameter, which can only make a later success
    /// count for less.
    private static func parameters(of path: EndpointPath, template: [Substring]) -> [String] {
        let named = template.count == path.segments.count ? template.map(Optional.some) : path.segments.map { _ in nil }
        return zip(path.segments, named).compactMap { segment, name -> String? in
            guard case .parameter(let value) = segment, name != Self.transactionParameter else {
                return nil
            }
            return value
        }
    }

    /// The template segment of the transaction ID the spec gives every request that the server de-duplicates.
    private static let transactionParameter: Substring = "{txnId}"
}
