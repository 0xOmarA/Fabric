package import FabricCore
package import FabricCrypto
package import FabricJSON
internal import FabricStore
package import FabricWork

/// The persisted state of one `e2ee.shareHistory` intent (EI 1.30): the room, the invitee and how far the
/// bundle got. The bundle's ciphertext and attachment key live here between building and sending, inside the
/// sealed payload (DC 2.4), so a retried upload sends the same bytes and a resumed intent never rebuilds a
/// bundle the invitee may already hold.
///
/// JSON form `{"room": id, "invitee": id, "stage": s, ...}` with stage `planned`; `restoring` with the members of
/// `ShareRestore`; `built` with `ciphertext`
/// (Base64), `encryption`, `keys` and `withheld`; `uploaded` with `url` and `encryption`; or `querying` with
/// `url`, `encryption` and `query` (`{"nid": n, "user": id, "gen": g}`).
package struct ShareHistoryPayload: IntentPayload {
    /// The room whose history is shared.
    package let room: RoomId
    /// The invited user.
    package let invitee: UserId
    /// How far the bundle got.
    package let stage: ShareHistoryStage

    /// A payload from its parts.
    package init(room: RoomId, invitee: UserId, stage: ShareHistoryStage) {
        self.room = room
        self.invitee = invitee
        self.stage = stage
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        invitee = try json.decode(UserId.self, at: "invitee")
        switch try json.decode(String.self, at: "stage") {
        case "planned":
            stage = .planned
        case "restoring":
            stage = .restoring(try ShareRestore(json: json))
        case "built":
            guard let ciphertext = try? Base64.decode(try json.decode(String.self, at: "ciphertext")) else {
                throw PayloadIDs.violation("e2ee.shareHistory.ciphertext")
            }
            stage = .built(
                BuiltBundle(
                    ciphertext: ciphertext, encryption: try EncryptedFileCoding.encryption(payload: try json.member("encryption")),
                    roomKeys: try json.decode(Int.self, at: "keys"), withheld: try json.decode(Int.self, at: "withheld")))
        case "uploaded":
            stage = .uploaded(try Self.uploaded(json))
        case "querying":
            let query = try json.member("query")
            guard let nid = try? UserNid(try query.decode(Int64.self, at: "nid")),
                let generation = try? DirtyGeneration(try query.decode(Int64.self, at: "gen"))
            else {
                throw PayloadIDs.violation("e2ee.shareHistory.query")
            }
            stage = .querying(
                try Self.uploaded(json), PendingQuery(nid: nid, user: try query.decode(UserId.self, at: "user"), generation: generation))
        default:
            throw PayloadIDs.violation("e2ee.shareHistory.stage")
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        var object = JSONObject(members: [
            JSONObject.Member(key: "room", value: room.jsonValue()), JSONObject.Member(key: "invitee", value: invitee.jsonValue()),
        ])
        switch stage {
        case .planned:
            object["stage"] = "planned"
        case .restoring(let restore):
            object["stage"] = "restoring"
            restore.write(into: &object)
        case .built(let built):
            object["stage"] = "built"
            object["ciphertext"] = .string(Base64.encode(built.ciphertext))
            object["encryption"] = EncryptedFileCoding.payload(of: built.encryption)
            object["keys"] = .number(JSONNumber(built.roomKeys))
            object["withheld"] = .number(JSONNumber(built.withheld))
        case .uploaded(let uploaded):
            object["stage"] = "uploaded"
            Self.write(uploaded, into: &object)
        case .querying(let uploaded, let query):
            object["stage"] = "querying"
            Self.write(uploaded, into: &object)
            object["query"] = [
                "nid": .number(JSONNumber(query.nid.value)), "user": query.user.jsonValue(), "gen": .number(JSONNumber(query.generation.value)),
            ]
        }
        return .object(object)
    }

    /// The same share at `stage`.
    func at(_ stage: ShareHistoryStage) -> ShareHistoryPayload {
        ShareHistoryPayload(room: room, invitee: invitee, stage: stage)
    }

    /// Decodes the members of an uploaded bundle.
    private static func uploaded(_ json: JSONView) throws(JSONDecodingError) -> UploadedBundle {
        UploadedBundle(url: try json.decode(MxcUri.self, at: "url"), encryption: try EncryptedFileCoding.encryption(payload: try json.member("encryption")))
    }

    /// Writes the members of an uploaded bundle.
    private static func write(_ uploaded: UploadedBundle, into object: inout JSONObject) {
        object["url"] = uploaded.url.jsonValue()
        object["encryption"] = EncryptedFileCoding.payload(of: uploaded.encryption)
    }
}

/// How far a history share got.
package enum ShareHistoryStage: Sendable, Equatable {
    /// Nothing built yet.
    case planned
    /// The room's sessions are being restored from the backup before the bundle is built.
    case restoring(ShareRestore)
    /// The bundle is encrypted and waits for its upload.
    case built(BuiltBundle)
    /// The bundle is uploaded; the invitee's devices are about to be queried.
    case uploaded(UploadedBundle)
    /// The invitee's device list was marked dirty at this generation; the notices wait for the tracker loop's answer.
    case querying(UploadedBundle, PendingQuery)
}

/// An encrypted bundle not uploaded yet.
package struct BuiltBundle: Sendable, Equatable {
    /// The ciphertext.
    package let ciphertext: [UInt8]
    /// Its key, IV and hash.
    package let encryption: AttachmentEncryption
    /// Sessions in `room_keys`.
    package let roomKeys: Int
    /// Sessions in `withheld`.
    package let withheld: Int
}

/// An uploaded bundle.
package struct UploadedBundle: Sendable, Equatable {
    /// Where it lives.
    package let url: MxcUri
    /// Its key, IV and hash.
    package let encryption: AttachmentEncryption
}

/// The steps of `e2ee.shareHistory`.
package enum ShareHistoryStep: String, IntentStep {
    /// Checks the history visibility and the room's restore (local).
    case prepare
    /// Fetches the room's keys from the backup and decrypts them off the writer (remote).
    case restore
    /// Merges the next batch of the fetched keys, at most 250 per transaction (local, repeated).
    case merge
    /// Builds and encrypts the bundle (local).
    case build
    /// Uploads the bundle (remote).
    case upload
    /// Queues the notices once the tracker loop answered for the invitee's devices, else hands the wait on (local).
    case query
}
