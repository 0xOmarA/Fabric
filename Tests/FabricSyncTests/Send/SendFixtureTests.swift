import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricWork
import Foundation
import Testing

/// Released payloads of the send pipeline's intent kinds and commands decode in this build into the value they
/// encode back to (backbone 4.2, DC 5.6, attack R3-INTEGRITY-10): a row or inbox command written by the other
/// role's build still runs here. One fixture per kind, version and stage.
struct SendFixtureTests {
    /// One released payload.
    struct Fixture: Sendable, CustomTestStringConvertible {
        /// What it is.
        let name: String
        /// The JSON text as version 1 writes it.
        let json: String
        /// The payload or command that owns these bytes.
        let type: any JSONCodable.Type

        /// The fixture's name.
        var testDescription: String { name }
    }

    /// Version 1 payloads, frozen at release.
    static let released: [Fixture] = [
        Fixture(name: "sendRoomEvent fresh", json: #"{"room":"!r:x.test","lane":"room","txn":"fabA","type":"m.room.message","target":{"target":"none"},"media":{"none":true},"stage":{"stage":"fresh"}}"#, type: SendRoomEventPayload.self),
        Fixture(name: "sendRoomEvent waiting", json: #"{"room":"!r:x.test","lane":{"call":"c1"},"txn":"fabA","type":"m.call.invite","target":{"target":"pending","txn":"fabB"},"media":{"none":true},"stage":{"stage":"waiting","since":7}}"#, type: SendRoomEventPayload.self),
        Fixture(name: "sendRoomEvent members", json: #"{"room":"!r:x.test","lane":"room","txn":"fabA","type":"m.room.message","target":{"target":"event","event":"$e"},"media":{"none":true},"stage":{"stage":"fetchingMembers","fetch":{"at":"s9","issued":12,"epoch":3,"gap":1}}}"#, type: SendRoomEventPayload.self),
        Fixture(name: "sendRoomEvent sharing", json: #"{"room":"!r:x.test","lane":"room","txn":"fabA","type":"m.room.message","target":{"target":"none"},"media":{"none":true},"stage":{"stage":"sharing","since":4,"recheck":{"after":10000}}}"#, type: SendRoomEventPayload.self),
        Fixture(name: "sendRoomEvent prepared", json: #"{"room":"!r:x.test","lane":"room","txn":"fabA","type":"m.room.message","target":{"target":"none"},"media":{"none":true},"stage":{"stage":"prepared","shares":{"session":{"session":"AAAA"},"after":["000102030405060708090a0b0c0d0e0f"]}}}"#, type: SendRoomEventPayload.self),
        Fixture(name: "sendRoomEvent frozen", json: #"{"room":"!r:x.test","lane":"room","txn":"fabA","type":"m.room.message","target":{"target":"none"},"media":{"none":true},"stage":{"stage":"frozen","frozen":{"type":"m.room.encrypted","content":{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AwgA"},"w":5}}}"#, type: SendRoomEventPayload.self),
        Fixture(name: "sendRoomEvent media", json: #"{"room":"!r:x.test","lane":"room","txn":"fabA","type":"m.room.message","target":{"target":"none"},"media":{"mode":"ciphertext","file":{"staged":\#(Self.staged),"state":{"upload":"created","uri":"mxc://x.test/m1"}},"thumbnail":{"thumbnail":"skipped","upload":{"staged":\#(Self.staged),"state":{"upload":"pending"}}}},"stage":{"stage":"fetchingEncryption","issued":2}}"#, type: SendRoomEventPayload.self),
        Fixture(name: "redact", json: #"{"room":"!r:x.test","txn":"fabR","target":{"target":"pending","txn":"fabA"},"reason":"typo"}"#, type: RedactPayload.self),
        Fixture(name: "setState", json: #"{"command":{"room":"!r:x.test","type":"m.room.topic","key":"","content":{"topic":"t"}},"sent":"$s"}"#, type: SetStatePayload.self),
        Fixture(name: "membership", json: #"{"room":"!r:x.test","action":{"action":"kick","user":"@b:x.test"},"reason":null}"#, type: MembershipCommand.self),
        Fixture(name: "createRoom", json: #"{"request":{"name":"n","creation_content":{"app.fabric.idempotency_key":"k"}},"key":"k","purpose":{"direct":"@b:x.test"},"room":"!r:x.test"}"#, type: RoomCreationPayload.self),
        Fixture(name: "stagedMedia", json: #"{"uri":"mxc://x.test/m1","staged":\#(Self.staged),"expires":10007}"#, type: StagedMediaPayload.self),
        Fixture(name: "sendRoomEvent command", json: #"{"room":"!r:x.test","txn":"fabA","lane":"room","type":"m.room.message","content":{"msgtype":"m.text","body":"b"},"kind":1,"target":{"target":"none"},"thread":{"thread":"$root"},"attachment":{"file":\#(Self.staged),"thumbnail":null}}"#, type: SendRoomEventCommand.self),
        Fixture(name: "editOutgoing command", json: #"{"room":"!r:x.test","item":"fabA","content":{"body":"e"},"replacement":"fabE"}"#, type: EditOutgoingCommand.self),
        Fixture(name: "cancelOutgoing command", json: #"{"room":"!r:x.test","item":"fabA"}"#, type: CancelOutgoingCommand.self),
        Fixture(name: "retryOutgoing command", json: #"{"room":"!r:x.test","item":"fabA"}"#, type: RetryOutgoingCommand.self),
        Fixture(name: "redact command", json: #"{"room":"!r:x.test","target":{"target":"event","event":"$e"},"reason":null,"txn":"fabR"}"#, type: RedactCommand.self),
        Fixture(name: "setState command", json: #"{"room":"!r:x.test","type":"m.room.name","key":"","content":{"name":"n"}}"#, type: SetStateCommand.self),
        Fixture(name: "createRoom command", json: #"{"request":{"name":"n","preset":"private_chat"}}"#, type: CreateRoomCommand.self),
        Fixture(name: "openDM command", json: #"{"user":"@b:x.test"}"#, type: OpenDMCommand.self),
    ]

    /// Version 2 payloads of `sync.sendRoomEvent` and `sync.openDM` (CR-W7-9), frozen at release: an in-room
    /// verification request and flow event on the room's verification lane, and a direct chat created to send a
    /// verification request; and of `sync.stagedMedia`, which records how its file went up (C-13).
    static let releasedVersionTwo: [Fixture] = [
        Fixture(name: "sendRoomEvent verification request", json: #"{"room":"!r:x.test","lane":{"verification":"request","peer":"@b:x.test"},"txn":"fabV","type":"m.room.message","target":{"target":"none"},"media":{"none":true},"stage":{"stage":"fresh"}}"#, type: SendRoomEventPayload.self),
        Fixture(name: "sendRoomEvent verification event", json: #"{"room":"!r:x.test","lane":{"verification":"event","peer":"@b:x.test"},"txn":"fabV","type":"m.key.verification.ready","target":{"target":"none"},"media":{"none":true},"stage":{"stage":"frozen","frozen":{"type":"m.room.encrypted","content":{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AwgA"},"w":5}}}"#, type: SendRoomEventPayload.self),
        Fixture(name: "stagedMedia with how it went up", json: #"{"uri":"mxc://x.test/m1","staged":\#(Self.staged),"mode":"ciphertext","expires":10007}"#, type: StagedMediaPayload.self),
        Fixture(name: "openDM verification request", json: #"{"request":{"invite":["@b:x.test"],"creation_content":{"app.fabric.idempotency_key":"k"}},"key":"k","purpose":{"direct":"@b:x.test","verificationRequest":{"msgtype":"m.key.verification.request","body":"b","from_device":"D","methods":["m.sas.v1"],"to":"@b:x.test"}},"room":null}"#, type: RoomCreationPayload.self),
    ]

    /// Version 4 payloads of `sync.sendRoomEvent` (R181), frozen at release: a reserved media ID with its
    /// `unused_expires_at` and a part whose ID replaced an expired one; and the first payloads of `sync.setRoomPhoto` and
    /// its command (R184).
    static let releasedVersionFour: [Fixture] = [
        Fixture(name: "sendRoomEvent media with expiry and renewal", json: #"{"room":"!r:x.test","lane":"room","txn":"fabA","type":"m.room.message","target":{"target":"none"},"media":{"mode":"plaintext","file":{"staged":\#(Self.staged),"state":{"upload":"created","uri":"mxc://x.test/m2","expires":1700000086400},"renewal":"replaced"},"thumbnail":{"thumbnail":"file","upload":{"staged":\#(Self.staged),"state":{"upload":"pending"},"renewal":"replaced"}}},"stage":{"stage":"fresh"}}"#, type: SendRoomEventPayload.self),
        Fixture(name: "setRoomPhoto", json: #"{"command":{"room":"!r:x.test","image":\#(Self.staged),"w":64,"h":48},"upload":{"staged":\#(Self.staged),"state":{"upload":"created","uri":"mxc://x.test/p1"}}}"#, type: SetRoomPhotoPayload.self),
        Fixture(name: "setRoomPhoto command", json: #"{"room":"!r:x.test","image":\#(Self.staged)}"#, type: SetRoomPhotoCommand.self),
    ]

    /// A staged file's payload form: a leaf name, the size and MIME type, and a 32-byte key, IV and hash.
    private static let staged =
        #"{"name":"0123abcd","size":10,"mimetype":"image/png","key":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","iv":"AAAAAAAAAAAAAAAAAAAAAA","sha256":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}"#

    /// Keep the exact release examples, including verification lanes, upload expiry and renewal.
    @Test(arguments: released + releasedVersionTwo + releasedVersionFour)
    func releasedPayloadDecodesIntoTheValueItEncodes(_ fixture: Fixture) throws {
        let document = try JSONDocument.parse(Array(fixture.json.utf8))
        let encoded = try fixture.type.init(json: document.root).jsonValue()

        #expect(encoded == (try document.root.value()))
    }

    /// A media payload written before version 4 reads its reserved media ID with no expiry and as the original one, so
    /// it is uploaded to as before and may still be replaced once; this build writes version 5 and reads from version 1.
    @Test func mediaPayloadBeforeVersionFourReadsWithoutExpiryAsAnOriginalId() throws {
        let fixture = try #require(Self.released.first { $0.name == "sendRoomEvent media" })
        let document = try JSONDocument.parse(Array(fixture.json.utf8))

        let payload = try SendRoomEventKind.decodePayload(document.root, version: try PayloadVersion(3))
        let versions = SendRoomEventKind.payloadVersions

        guard case .files(let uploads) = payload.media else {
            Issue.record("no files: \(payload.media)")
            return
        }
        #expect(uploads.file.state == .created(ReservedMedia(uri: try MxcUri("mxc://x.test/m1"), expiry: .unstated)))
        #expect(uploads.file.renewal == .original)
        #expect(versions == DeclaredPayloadVersions(oldestReadable: 1, current: 5))
    }

    /// A send confined to unencrypted rooms (version 5, agent access 4.10) keeps its `only` through a round trip, and a
    /// version 4 payload, which has none, reads as going into any room and encodes back unchanged.
    @Test func confinedPayloadKeepsItsConfinementAndAnOlderOneGoesAnywhere() throws {
        let older = try #require(Self.released.first { $0.name == "sendRoomEvent fresh" })
        let confined = older.json.replacingOccurrences(of: #""stage":{"stage":"fresh"}}"#, with: #""stage":{"stage":"fresh"},"only":"unencrypted"}"#)
        let document = try JSONDocument.parse(Array(confined.utf8))
        let olderDocument = try JSONDocument.parse(Array(older.json.utf8))

        let payload = try SendRoomEventKind.decodePayload(document.root, version: try PayloadVersion(5))
        let olderPayload = try SendRoomEventKind.decodePayload(olderDocument.root, version: try PayloadVersion(4))

        #expect(payload.confinement == .unencryptedRooms)
        #expect(payload.jsonValue() == (try document.root.value()))
        #expect(olderPayload.confinement == .anyRoom)
        #expect(olderPayload.jsonValue() == (try olderDocument.root.value()))
    }

    /// A staged file whose name could leave the staging folder is refused when its payload is read.
    @Test func stagedNameOutsideTheStagingFolderIsRefused() throws {
        let json = Self.staged.replacingOccurrences(of: "0123abcd", with: "../escape")

        let decoded = Result { try StagedUpload(json: try JSONDocument.parse(Array(json.utf8)).root) }

        #expect((try? decoded.get()) == nil)
    }
}
