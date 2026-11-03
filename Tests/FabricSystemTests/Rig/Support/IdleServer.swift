import FabricAPI
import FabricJSON
import FabricTestServer

/// The endpoints an idle agent calls that `ServerModel` has no route for, answered as a homeserver without OAuth
/// answers them, so an idle scenario runs against a server and not one that leaves requests parked until the client's
/// deadline withdraws them.
enum IdleServer {
    /// `GET /_matrix/client/versions`: the versions this server speaks.
    static let versions = RequestPattern(.get, "/_matrix/client/versions")
    /// `GET /_matrix/client/v1/auth_metadata`: no OAuth 2.0 server, `404 M_UNRECOGNIZED`.
    static let authMetadata = RequestPattern(.get, "/_matrix/client/v1/auth_metadata")
    /// `GET /_matrix/client/v3/capabilities`: the room versions (12 by default, as `ServerModel`) and a password change.
    static let capabilities = RequestPattern(.get, "/_matrix/client/v3/capabilities")
    /// `GET /_matrix/client/v1/media/config`: the upload limit.
    static let mediaConfig = RequestPattern(.get, "/_matrix/client/v1/media/config")
    /// `GET /_matrix/client/v3/room_keys/version`: no key backup exists, `404 M_NOT_FOUND`.
    static let backupVersion = RequestPattern(.get, "/_matrix/client/v3/room_keys/version")
    /// `POST /_matrix/client/v3/keys/device_signing/upload`: the cross-signing keys are taken, `200 {}`.
    static let deviceSigningUpload = RequestPattern(.post, "/_matrix/client/v3/keys/device_signing/upload")

    /// Gives `server` a standing answer for each of them.
    static func answer(_ server: MemoryHomeserver) {
        server.answerAlways(versions, with: .response(.ok(["versions": ["v1.11", "v1.12"]])))
        server.answerAlways(authMetadata, with: .response(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "Unrecognized request")))
        server.answerAlways(
            capabilities,
            with: .response(
                .ok([
                    "capabilities": [
                        "m.change_password": ["enabled": true],
                        "m.room_versions": ["default": "12", "available": ["10": "stable", "11": "stable", "12": "stable"]],
                    ]
                ])))
        server.answerAlways(mediaConfig, with: .response(.ok(["m.upload.size": 52_428_800])))
        server.answerAlways(backupVersion, with: .response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "No current backup version")))
        server.answerAlways(deviceSigningUpload, with: .response(.ok([:])))
    }
}
