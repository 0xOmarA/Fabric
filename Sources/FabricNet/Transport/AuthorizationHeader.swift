import FabricCore
import Foundation

/// The one function that puts an access token, the homeserver's or an identity server's, on the wire (ES 1.3.3,
/// 1.2.8, backbone 7.3).
///
/// This file is FabricNet's only entry on the reveal allowlist (lint L5): the token leaves its unloggable
/// wrapper here, in the `Authorization` header, and nowhere else. No URL ever carries a token (lint L14
/// forbids the query form), and the session delegate strips the header on a redirect to another origin.
enum AuthorizationHeader {
    /// Sets `Authorization: Bearer <token>` on `request` when `authorization` carries a token.
    static func apply(_ authorization: RequestAuthorization, to request: inout URLRequest) {
        switch authorization {
        case .bearer(let token):
            request.setValue("Bearer " + token.revealForAuthorizationHeader(), forHTTPHeaderField: "Authorization")
        case .identityBearer(let token):
            request.setValue("Bearer " + token.revealForAuthorizationHeader(), forHTTPHeaderField: "Authorization")
        case .none:
            break
        }
    }
}
