internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricWork

/// The single requests of identity operations (EI 1.28, 1.27): the cross-signing upload with its interactive
/// authentication, the own `/keys/query`, this device's signature upload, and the backup version endpoints.
///
/// Each call is exactly one request through the coordinator; the kind decides what a failure means and where
/// a step resumes. A 404 `M_NOT_FOUND` of a version read is a confirmed absence, and of a version delete is an
/// already deleted version.
struct OperationRequests: Sendable {
    /// This device.
    let device: OwnDevice
    /// The request coordinator.
    let sender: any RequestSender

    /// `POST /keys/device_signing/upload` with `upload` and the current `auth`; a 401 with flows is a challenge,
    /// not a failure.
    func publish(_ upload: JSONObject, authentication: IdentityAuthentication, trace: TraceID) async throws(RemoteFailure) -> PublishOutcome {
        var body = upload
        if case .submitting(let auth) = authentication {
            body[JSONKey("auth")] = auth.jsonValue()
        }
        let request: UploadCrossSigningKeysRequest
        do {
            request = try UploadCrossSigningKeysRequest(json: try JSONDocument.parse(JSONValue.object(body).encoded()).root)
        } catch {
            throw .classified(.localFault)
        }
        do {
            _ = try await sender.send(UploadCrossSigningKeys(request: request), scope: device.scope, options: options(trace))
            return .published
        } catch {
            if case .interactiveAuthRequired(let challenge) = error {
                return .challenged(challenge)
            }
            throw RemoteFailure(e2ee: error)
        }
    }

    /// `POST /keys/query` for this account's own keys.
    func ownKeys(trace: TraceID) async throws(RemoteFailure) -> DeviceKeysQueryResult {
        do {
            return try await sender.send(DeviceKeysQuery(users: [device.user]), scope: device.scope, options: options(trace)).value
        } catch {
            throw RemoteFailure(e2ee: error)
        }
    }

    /// `POST /keys/signatures/upload` with `body`; the response's `failures` is a refusal.
    func uploadSignature(_ body: JSONObject, trace: TraceID) async throws(RemoteFailure) -> SignatureUploadOutcome {
        guard let content = try? JSONMap<JSONMap<JSONObject>>(json: try JSONDocument.parse(JSONValue.object(body).encoded()).root) else {
            throw .classified(.localFault)
        }
        do {
            let received = try await sender.send(UploadCrossSigningSignatures(content: content), scope: device.scope, options: options(trace))
            guard let failures = received.value.failures, !failures.entries.isEmpty else {
                return .uploaded
            }
            return .refused
        } catch {
            if case .rejected = error {
                return .refused
            }
            throw RemoteFailure(e2ee: error)
        }
    }

    /// `GET /room_keys/version`; 404 is `.none`.
    func currentVersion(trace: TraceID) async throws(RemoteFailure) -> VersionRead {
        do {
            let received = try await sender.send(GetRoomKeysVersionCurrent(), scope: device.scope, options: options(trace))
            return .version(ServerBackupVersion(received.value))
        } catch .rejected(.notFound, _) {
            return .none
        } catch {
            throw RemoteFailure(e2ee: error)
        }
    }

    /// `POST /room_keys/version` with `authData`.
    func createVersion(_ authData: JSONObject, trace: TraceID) async throws(RemoteFailure) -> BackupVersionID {
        let request = PostRoomKeysVersionRequest(algorithm: .mMegolmBackupV1Curve25519AesSha2, authData: authData)
        do {
            return try await sender.send(PostRoomKeysVersion(request: request), scope: device.scope, options: options(trace)).value.version
        } catch {
            throw RemoteFailure(e2ee: error)
        }
    }

    /// `PUT /room_keys/version/{v}` with the version's algorithm and `authData`.
    func updateVersion(_ version: ServerBackupVersion, authData: JSONObject, trace: TraceID) async throws(RemoteFailure) {
        let request = PutRoomKeysVersionRequest(
            algorithm: PutRoomKeysVersionRequestAlgorithm(wireValue: version.algorithm), authData: authData, version: version.version.rawValue)
        do {
            _ = try await sender.send(PutRoomKeysVersion(version: version.version, request: request), scope: device.scope, options: options(trace))
        } catch {
            throw RemoteFailure(e2ee: error)
        }
    }

    /// `DELETE /room_keys/version/{v}`; a version already gone counts as deleted.
    func deleteVersion(_ version: BackupVersionID, trace: TraceID) async throws(RemoteFailure) {
        do {
            _ = try await sender.send(DeleteRoomKeysVersion(version: version), scope: device.scope, options: options(trace))
        } catch .rejected(.notFound, _) {
            return
        } catch {
            throw RemoteFailure(e2ee: error)
        }
    }

    /// The options of every request: the user is waiting.
    private func options(_ trace: TraceID) -> SendOptions {
        SendOptions(priority: .userInitiated, trace: trace)
    }
}

/// What the identity upload got.
enum PublishOutcome: Sendable, Equatable {
    /// The server accepted the keys.
    case published
    /// The server asked for user-interactive authentication.
    case challenged(UIAChallenge)
}

/// What a signature upload got.
package enum SignatureUploadOutcome: Sendable, Equatable {
    /// Accepted with no failures.
    case uploaded
    /// The server refused the signature.
    case refused
}
