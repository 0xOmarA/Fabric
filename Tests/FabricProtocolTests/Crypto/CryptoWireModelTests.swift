import FabricCore
import FabricJSON
import FabricProtocol
import Foundation
import Testing

extension FabricProtocolSuite {
    /// The key, to-device and backup wire objects of EI 1.4: strict where security depends on a member,
    /// lenient elsewhere, open enums and verbatim unknown members.
    @Suite struct CryptoWireModelTests {
        /// Whether `value` encodes to the same members as the JSON in `text`.
        private func sameMembers(_ value: JSONValue, as text: String) throws -> Bool {
            Support.normalised(value) == (try Support.normalised(Support.parse(text).value()))
        }

        /// A forwarded key chain written as one string is accepted and re-encoded as one string, and the
        /// list form stays a list.
        @Test func forwardedKeyChainAcceptsStringAndListForms() throws {
            // Arrange
            let head = #""algorithm":"m.megolm.v1.aes-sha2","room_id":"!r:a","sender_key":"SK","session_id":"S","session_key":"K","sender_claimed_ed25519_key":"E""#
            let string = "{\(head),\"forwarding_curve25519_key_chain\":\"abc\"}"
            let list = "{\(head),\"forwarding_curve25519_key_chain\":[\"a\",\"b\"]}"

            // Act
            let single = try ForwardedRoomKeyContent(json: Support.parse(string))
            let many = try ForwardedRoomKeyContent(json: Support.parse(list))

            // Assert
            #expect(single.forwardingChain == .single("abc"))
            #expect(many.forwardingChain == .list(["a", "b"]))
            #expect(single.forwardingChain?.keys == ["abc"])
            #expect(try sameMembers(single.jsonValue(), as: string))
            #expect(try sameMembers(many.jsonValue(), as: list))
        }

        /// A room key's `shared_history` is lenient and absent reads as false in the value's own accessor
        /// terms, while the algorithm, room, session and key are strict.
        @Test func roomKeyIsStrictOnKeyMaterialAndLenientOnSharedHistory() throws {
            // Arrange
            let good = #"{"algorithm":"m.megolm.v1.aes-sha2","room_id":"!r:a","session_id":"S","session_key":"K","shared_history":"yes"}"#
            let missingKey = #"{"algorithm":"m.megolm.v1.aes-sha2","room_id":"!r:a","session_id":"S"}"#

            // Act
            let key = try RoomKeyContent(json: Support.parse(good))
            let failure = #expect(throws: JSONDecodingError.self) { try RoomKeyContent(json: Support.parse(missingKey)) }

            // Assert
            #expect(key.sharedHistory == nil)
            #expect(key.extensions["shared_history"] == "yes")
            #expect(key.algorithm == .megolmV1)
            #expect(failure?.failure == .missingKey("session_key"))
            #expect(try sameMembers(key.jsonValue(), as: good))
        }

        /// An Olm payload must carry the Ed25519 keys of both sides and decode a present
        /// `sender_device_keys`; a payload without them does not decode.
        @Test func olmPayloadRequiresEd25519KeysAndValidDeviceKeys() throws {
            // Arrange
            let base = #""type":"m.room_key","content":{"a":1},"sender":"@a:b","recipient":"@c:d""#
            let good = "{\(base),\"recipient_keys\":{\"ed25519\":\"R\"},\"keys\":{\"ed25519\":\"S\"},\"org.example.room\":\"!r:a\"}"
            let noOwnKey = "{\(base),\"recipient_keys\":{\"ed25519\":\"R\"},\"keys\":{\"curve25519\":\"S\"}}"
            let badDeviceKeys = "{\(base),\"recipient_keys\":{\"ed25519\":\"R\"},\"keys\":{\"ed25519\":\"S\"},\"sender_device_keys\":{}}"

            // Act
            let payload = try OlmPayload(json: Support.parse(good))
            let missing = #expect(throws: JSONDecodingError.self) { try OlmPayload(json: Support.parse(noOwnKey)) }
            let invalid = #expect(throws: JSONDecodingError.self) { try OlmPayload(json: Support.parse(badDeviceKeys)) }

            // Assert
            #expect(payload.keys[.ed25519] == "S")
            #expect(payload.recipientKeys[.ed25519] == "R")
            #expect(payload.type == "m.room_key")
            #expect(payload.extensions["org.example.room"] == "!r:a")
            #expect(missing?.path == [.key("keys")])
            #expect(invalid?.path == [.key("sender_device_keys"), .key("user_id")])
            #expect(try sameMembers(payload.jsonValue(), as: good))
        }

        /// The ciphertext of `m.room.encrypted` follows the algorithm: a string for Megolm, a map for Olm;
        /// an unsupported algorithm keeps every member.
        @Test func encryptedContentFollowsItsAlgorithm() throws {
            // Arrange
            let megolm = #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AwgA","session_id":"S","device_id":"D","sender_key":"K","m.relates_to":{"rel_type":"m.thread","event_id":"$r:a"}}"#
            let olm = #"{"algorithm":"m.olm.v1.curve25519-aes-sha2","sender_key":"S","ciphertext":{"R1":{"type":0,"body":"b0"},"R2":{"type":1,"body":"b1"}}}"#
            let other = #"{"algorithm":"org.example.crypt","ciphertext":{"x":1}}"#

            // Act
            let first = try EncryptedEventContent(json: Support.parse(megolm))
            let second = try EncryptedEventContent(json: Support.parse(olm))
            let third = try EncryptedEventContent(json: Support.parse(other))
            let wrongShape = #expect(throws: JSONDecodingError.self) {
                try EncryptedEventContent(
                    json: Support.parse(#"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":{"R":{"type":0,"body":"b"}}}"#))
            }

            // Assert
            guard case .megolm(let session) = first.payload, case .olm(let messages) = second.payload,
                case .unsupported(let name) = third.payload
            else {
                Issue.record("unexpected payloads \(first.payload) \(second.payload) \(third.payload)")
                return
            }
            #expect(session.ciphertext == "AwgA")
            #expect(session.sessionId?.rawValue == "S")
            #expect(first.relatesTo?.relationType == .thread)
            #expect(messages.messages.map(\.recipientKey) == ["R1", "R2"])
            #expect(messages.messages.map(\.type) == [0, 1])
            #expect(name == "org.example.crypt")
            #expect(third.extensions["ciphertext"] != nil)
            #expect(wrongShape?.path == [.key("ciphertext")])
            #expect(try [first, second, third].enumerated().allSatisfy {
                try sameMembers($0.element.jsonValue(), as: [megolm, olm, other][$0.offset])
            })
        }

        /// The JSON of an encrypted attachment with the given version, key algorithm and `hashes` object.
        private static func encryptedFile(version: String, algorithm: String, hashes: String = #"{"sha256":"h"}"#) -> String {
            let url = "mxc:" + "//a/b"
            return
                #"{"v":"\#(version)","url":"\#(url)","key":{"alg":"\#(algorithm)","k":"k","kty":"oct","key_ops":["encrypt"],"ext":true},"iv":"i","hashes":\#(hashes)}"#
        }

        /// An encrypted attachment is supported only as `v2` with an `A256CTR` key; other versions and
        /// algorithms decode and are reported as unsupported, and a file without its digest does not decode.
        @Test func encryptedFileIsSupportedOnlyAsV2WithA256CTR() throws {
            // Arrange

            // Act
            let supported = try EncryptedFile(json: Support.parse(Self.encryptedFile(version: "v2", algorithm: "A256CTR")))
            let newer = try EncryptedFile(json: Support.parse(Self.encryptedFile(version: "v3", algorithm: "A256CTR")))
            let otherAlgorithm = try EncryptedFile(json: Support.parse(Self.encryptedFile(version: "v2", algorithm: "A128CTR")))
            let noDigest = #expect(throws: JSONDecodingError.self) {
                try EncryptedFile(json: Support.parse(Self.encryptedFile(version: "v2", algorithm: "A256CTR", hashes: "{}")))
            }

            // Assert
            #expect(supported.isSupported)
            #expect(!newer.isSupported)
            #expect(newer.version == .unknown("v3"))
            #expect(!otherAlgorithm.isSupported)
            #expect(otherAlgorithm.key.algorithm == .unknown("A128CTR"))
            #expect(noDigest?.path == [.key("hashes"), .key("sha256")])
            #expect(try sameMembers(newer.jsonValue(), as: Self.encryptedFile(version: "v3", algorithm: "A256CTR")))
        }

        /// The key that opens a shared file never prints (backbone 7.3): a received file description, rendered the way
        /// a log line renders a value (`\(cases:)`, in full and as the unified log shows it) and through reflection
        /// (`String(reflecting:)`), holds no trace of its `k`, while the content it re-encodes still carries the key
        /// unchanged, as the event it came in did.
        @Test func aSharedFilesKeyNeverPrintsAndStillEncodes() throws {
            // Arrange
            let key = "qcHRbQeHRGQ2lJxDvTsG0Eu1d6k9nW5bqXZoHUQWp7M"
            let url = "mxc:" + "//a/b"
            let text = #"{"v":"v2","url":"\#(url)","key":{"alg":"A256CTR","k":"\#(key)","kty":"oct","key_ops":["encrypt","decrypt"],"ext":true},"iv":"i","hashes":{"sha256":"h"}}"#

            // Act
            let file = try EncryptedFile(json: Support.parse(text))
            let printed = [
                LogCases.fullText(of: file), LogCases.publicText(of: file), LogCases.fullText(of: file.key), String(reflecting: file),
                String(describing: file.key),
            ]

            // Assert
            #expect(printed.allSatisfy { !$0.contains(key) }, "\(printed)")
            #expect(file.key.k.revealForAttachmentKey() == key)
            #expect(try sameMembers(file.jsonValue(), as: text))
        }

        /// A key map refuses a key that is not `algorithm:identifier`, keeps identifiers that contain
        /// colons and keeps its order.
        @Test func keyMapRefusesNamelessKeysAndKeepsOrder() throws {
            // Arrange
            let good = #"{"ed25519:AAA":"a","curve25519:B:C":"b"}"#
            let bad = #"{"ed25519":"a"}"#

            // Act
            let map = try KeyMap(json: Support.parse(good))
            let failure = #expect(throws: JSONDecodingError.self) { try KeyMap(json: Support.parse(bad)) }

            // Assert
            #expect(map.entries.map(\.id.identifier) == ["AAA", "B:C"])
            #expect(map[KeyID(algorithm: .curve25519, identifier: "B:C")] == "b")
            #expect(map.first(algorithm: .ed25519) == "a")
            #expect(failure?.failure == .constraint(JSONConstraintViolation(rule: "keyId.missingColon")))
            #expect(map.jsonValue().encoded() == Array(good.utf8))
        }

        /// A withheld notice and a key request keep codes and actions Fabric does not know, and a request
        /// cancellation has no body.
        @Test func withheldAndRequestCodesAreOpen() throws {
            // Arrange
            let withheld = #"{"algorithm":"m.megolm.v1.aes-sha2","sender_key":"K","code":"org.example.code","room_id":"!r:a","session_id":"S","reason":"why"}"#
            let request = #"{"action":"request_cancellation","requesting_device_id":"D","request_id":"r1"}"#
            let secret = #"{"action":"request","requesting_device_id":"D","request_id":"r2","name":"m.cross_signing.master"}"#

            // Act
            let notice = try RoomKeyWithheldContent(json: Support.parse(withheld))
            let cancel = try RoomKeyRequestContent(json: Support.parse(request))
            let ask = try SecretRequestContent(json: Support.parse(secret))

            // Assert
            #expect(notice.code == .unknown("org.example.code"))
            #expect(cancel.action == .requestCancellation)
            #expect(cancel.body == nil)
            #expect(ask.name == .crossSigningMaster)
            #expect(try sameMembers(notice.jsonValue(), as: withheld))
            #expect(try sameMembers(cancel.jsonValue(), as: request))
            #expect(try sameMembers(ask.jsonValue(), as: secret))
        }

        /// Secret storage objects: the passphrase default of 256 bits, the key description with and without
        /// its check, the default-key pointer and an encrypted secret under several keys.
        @Test func secretStorageObjectsDecodeWithTheirDefaults() throws {
            // Arrange
            let description = #"{"algorithm":"m.secret_storage.v1.aes-hmac-sha2","name":"Key","passphrase":{"algorithm":"m.pbkdf2","salt":"s","iterations":100000},"iv":"i","mac":"m"}"#
            let plain = #"{"algorithm":"org.example.other"}"#
            let secret = #"{"encrypted":{"K1":{"iv":"i","ciphertext":"c","mac":"m"},"K2":{"iv":"j","ciphertext":"d","mac":"n"}}}"#

            // Act
            let key = try SecretStorageKeyDescription(json: Support.parse(description))
            let other = try SecretStorageKeyDescription(json: Support.parse(plain))
            let encrypted = try EncryptedSecretContent(json: Support.parse(secret))
            let pointer = try DefaultKeyContent(json: Support.parse(#"{"key":"K1"}"#))

            // Assert
            #expect(key.passphrase?.effectiveBits == 256)
            #expect(key.passphrase?.iterations == 100_000)
            #expect(key.algorithm == .aesHmacSha2V1)
            #expect(other.algorithm == .unknown("org.example.other"))
            #expect(other.iv == nil)
            #expect(encrypted.encrypted.map(\.keyId) == ["K1", "K2"])
            #expect(encrypted.encrypted[1].ciphertext == "d")
            #expect(pointer.key == "K1")
            #expect(try sameMembers(key.jsonValue(), as: description))
            #expect(try sameMembers(encrypted.jsonValue(), as: secret))
        }

        /// Backed-up session data decodes without `sender_claimed_keys`, as some clients write it
        /// (matrix-rust-sdk#3211), and an exported session merges the room and session ID with it.
        @Test func backupSessionDataToleratesMissingClaimedKeys() throws {
            // Arrange
            let backup = #"{"algorithm":"m.megolm.v1.aes-sha2","sender_key":"K","session_key":"SK","forwarding_curve25519_key_chain":[]}"#
            let exported = #"{"algorithm":"m.megolm.v1.aes-sha2","sender_key":"K","session_key":"SK","sender_claimed_keys":{"ed25519":"E"},"forwarding_curve25519_key_chain":[],"room_id":"!r:a","session_id":"S","shared_history":true}"#
            let bundle = #"{"room_keys":[{"algorithm":"m.megolm.v1.aes-sha2","room_id":"!r:a","sender_key":"K","session_id":"S","session_key":"SK","sender_claimed_keys":{"ed25519":"E"}}],"withheld":[{"algorithm":"m.megolm.v1.aes-sha2","sender_key":"K","code":"m.unavailable"}]}"#

            // Act
            let session = try BackupSessionData(json: Support.parse(backup))
            let export = try ExportedSessionData(json: Support.parse(exported))
            let room = try RoomKeyBundle(json: Support.parse(bundle))

            // Assert
            #expect(session.senderClaimedKeys == nil)
            #expect(export.session.senderClaimedKeys?[.ed25519] == "E")
            #expect(export.roomId.rawValue == "!r:a")
            #expect(export.sessionId.rawValue == "S")
            #expect(room.roomKeys[0].senderClaimedKeys?[.ed25519] == "E")
            #expect(room.withheld?.first?.code == .unavailable)
            #expect(try sameMembers(session.jsonValue(), as: backup))
            #expect(try sameMembers(export.jsonValue(), as: exported))
            #expect(try sameMembers(room.jsonValue(), as: bundle))
        }

        /// The rollback marker keeps members a newer build added, so an older build rewriting it does not
        /// drop them.
        @Test func rollbackMarkerKeepsMembersAddedByNewerBuilds() throws {
            // Arrange
            let text = #"{"store_id":"c3RvcmU","watermark":42,"v":1,"app.fabric.future":{"x":true}}"#

            // Act
            let marker = try RollbackMarker(json: Support.parse(text))
            let advanced = RollbackMarker(
                storeId: marker.storeId, watermark: marker.watermark + 1, version: marker.version,
                extensions: marker.extensions)

            // Assert
            #expect(marker.watermark == 42)
            #expect(marker.extensions["app.fabric.future"] != nil)
            #expect(advanced.jsonValue() == (try Support.parse(text.replacingOccurrences(of: "42", with: "43")).value()))
        }
    }
}
