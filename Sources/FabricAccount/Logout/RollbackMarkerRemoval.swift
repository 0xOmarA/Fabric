internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import os

/// Removes the signing-out device's key from `app.fabric.rollback_markers` (EI 1.7, `RollbackMarkerDocument`) with the
/// session's own token, just before the session ends: `GET /account/whoami` names the device (the journal's record
/// keeps only the tokens), then the document is read and written back without that key. Best effort: any failure
/// is logged and the logout goes on, since the next write of any other device of the account drops the key of a
/// device the server no longer lists. A guest has no marker, and a document without the key is not written.
struct RollbackMarkerRemoval {
    /// The request coordinator.
    let sender: any RequestSender

    /// Removes the key of the device `token` belongs to.
    func remove(token: AccessToken, at homeserver: HomeserverURL, options: SendOptions) async {
        let scope = RequestScope.provisional(ProvisionalCredential(homeserver: homeserver, token: token))
        do throws(NetworkFailure) {
            let owner = try await sender.send(GetTokenOwner(), scope: scope, options: options).value
            guard owner.isGuest != true, let device = owner.deviceId else {
                return
            }
            let document: JSONObject
            do throws(NetworkFailure) {
                document = try await sender.send(GetAccountData(userId: owner.userId, type: RollbackMarkerDocument.type), scope: scope, options: options).value
            } catch .rejected(.notFound, _) {
                return
            }
            guard case .present = RollbackMarkerDocument.entry(of: device.rawValue, in: document),
                let without = RollbackMarkerDocument.setting(nil, for: device.rawValue, in: document)
            else {
                return
            }
            _ = try await sender.send(SetAccountData(userId: owner.userId, type: RollbackMarkerDocument.type, content: without), scope: scope, options: options)
            Log.identity.notice("logout: this device's rollback marker removed")
        } catch {
            Log.identity.notice("logout: rollback marker not removed: \(String(describing: error), privacy: .public)")
        }
    }
}

extension EndableSession {
    /// The session's access token, which the server still honours until the session ends.
    var access: AccessToken {
        switch self {
        case .legacy(let token): token
        case .oauth(let ending): ending.access
        }
    }
}
