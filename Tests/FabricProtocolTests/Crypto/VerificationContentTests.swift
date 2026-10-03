import FabricCore
import FabricJSON
import FabricProtocol
import Foundation
import Testing

extension FabricProtocolSuite {
    /// Verification events (spec `end_to_end_encryption.md`, EI 1.4), checked against a complete SAS
    /// exchange written by matrix-nio.
    @Suite struct VerificationContentTests {
        /// matrix-nio drives two `Sas` objects through start, accept, key, key, mac, mac and also makes a
        /// cancellation, printing every to-device message it would send.
        private static let nioExchange = """
            import base64, json, os, sys
            from nio.crypto import Sas, OlmDevice
            from nio.events import KeyVerificationStart, KeyVerificationAccept, KeyVerificationKey

            def key():
                return base64.b64encode(os.urandom(32)).decode().rstrip('=')

            alice_device = OlmDevice('@alice:a', 'ADEV', {'ed25519': key(), 'curve25519': key()})
            bob_device = OlmDevice('@bob:a', 'BDEV', {'ed25519': key(), 'curve25519': key()})
            alice = Sas('@alice:a', 'ADEV', alice_device.ed25519, bob_device, transaction_id='txn1')
            sent = []

            def send(message):
                sent.append({'type': message.type, 'content': message.content})
                return message

            def event(kind, message, sender):
                return kind.from_dict({'sender': sender, 'type': message.type, 'content': message.content})

            start = send(alice.start_verification())
            bob = Sas.from_key_verification_start(
                '@bob:a', 'BDEV', bob_device.ed25519, alice_device, event(KeyVerificationStart, start, '@alice:a'))
            accept = send(bob.accept_verification())
            alice.receive_accept_event(event(KeyVerificationAccept, accept, '@bob:a'))
            alice_key = send(alice.share_key())
            bob_key = send(bob.share_key())
            alice.receive_key_event(event(KeyVerificationKey, bob_key, '@bob:a'))
            bob.receive_key_event(event(KeyVerificationKey, alice_key, '@alice:a'))
            alice.accept_sas()
            bob.accept_sas()
            send(alice.get_mac())
            send(bob.get_mac())
            cancelled = Sas('@alice:a', 'ADEV', alice_device.ed25519, bob_device, transaction_id='txn2')
            cancelled.cancel()
            send(cancelled.get_cancellation())
            json.dump(sent, sys.stdout)
            """

        /// One message of the exchange.
        private struct Sent {
            /// The event type.
            let type: String
            /// The content as nio wrote it.
            let content: JSONValue
        }

        /// The messages nio produced, in order.
        private func exchange() throws -> [Sent] {
            let output = try Support.runPython(Self.nioExchange, arguments: [])
            guard output.status == 0 else {
                throw SupportError.unreadableOutput(output.standardError)
            }
            return try JSONDocument.parse(output.standardOutput).root.elements().map {
                Sent(type: try $0.decode(String.self, at: "type"), content: try $0.member("content").value())
            }
        }

        /// Decodes the content of a message of the exchange.
        private func verification(_ message: Sent) throws -> VerificationContent {
            let type = try #require(VerificationEventType(wireValue: message.type))
            return try VerificationContent(
                type: type, json: Support.parse(String(decoding: message.content.encoded(), as: UTF8.self)))
        }

        /// Every message of a complete exchange written by nio decodes with the fields nio put in it and
        /// encodes back to the same members.
        @Test func nioSasExchangeDecodesAndReencodesEqual() throws {
            // Arrange
            let sent = try exchange()

            // Act
            let decoded = try sent.map { try verification($0) }

            // Assert
            #expect(
                sent.map(\.type) == [
                    "m.key.verification.start", "m.key.verification.accept", "m.key.verification.key",
                    "m.key.verification.key", "m.key.verification.mac", "m.key.verification.mac",
                    "m.key.verification.cancel",
                ])
            #expect(decoded.map(\.type) == [.start, .accept, .key, .key, .mac, .mac, .cancel])
            #expect(decoded.allSatisfy { $0.route == .toDevice(transactionId: "txn1") || $0.route == .toDevice(transactionId: "txn2") })
            let reencoded = decoded.map { Support.normalised($0.jsonValue()) }
            #expect(reencoded == sent.map { Support.normalised($0.content) })
        }

        /// The start offers what nio offered, the accept chooses from it and commits, the key messages carry
        /// a key, the MACs name the devices' keys and the cancellation names its code.
        @Test func nioSasMessagesCarryTheirNegotiatedFields() throws {
            // Arrange
            let sent = try exchange()

            // Act
            let decoded = try sent.map { try verification($0) }

            // Assert
            guard case .start(let start) = decoded[0].body, case .sasV1(let offer) = start.method,
                case .accept(let accept) = decoded[1].body, case .key(let aliceKey) = decoded[2].body,
                case .mac(let mac) = decoded[4].body, case .cancel(let cancel) = decoded[6].body
            else {
                Issue.record("unexpected bodies \(decoded.map(\.body))")
                return
            }
            #expect(start.fromDevice.rawValue == "ADEV")
            #expect(offer.keyAgreementProtocols == [.curve25519, .curve25519HkdfSha256])
            #expect(offer.hashes == [.sha256])
            #expect(offer.messageAuthenticationCodes == [.hkdfHmacSha256])
            #expect(offer.shortAuthenticationStrings == [.emoji, .decimal])
            #expect(accept.hash == .sha256)
            #expect(!accept.commitment.isEmpty)
            #expect(!aliceKey.key.isEmpty)
            #expect(mac.mac.entries.map(\.id) == [KeyID(algorithm: .ed25519, identifier: "ADEV")])
            #expect(!mac.keys.isEmpty)
            #expect(cancel.code == .present(.user))
        }

        /// An in-room event names its flow by the `m.reference` relation to the request event, and a
        /// content that names neither a transaction nor a request does not decode.
        @Test func inRoomEventsAreRoutedByTheirRequestEvent() throws {
            // Arrange
            let inRoom = #"{"m.relates_to":{"rel_type":"m.reference","event_id":"$req:a"},"key":"abc"}"#
            let nowhere = #"{"key":"abc"}"#
            let wrongRelation = #"{"m.relates_to":{"rel_type":"m.thread","event_id":"$req:a"},"key":"abc"}"#

            // Act
            let routed = try VerificationContent(type: .key, json: Support.parse(inRoom))
            let missing = #expect(throws: JSONDecodingError.self) {
                try VerificationContent(type: .key, json: Support.parse(nowhere))
            }
            let wrong = #expect(throws: JSONDecodingError.self) {
                try VerificationContent(type: .key, json: Support.parse(wrongRelation))
            }

            // Assert
            #expect(routed.route == .inRoom(requestEventId: try EventId("$req:a")))
            #expect(missing?.failure == .missingKey("transaction_id"))
            #expect(wrong?.failure == .missingKey("transaction_id"))
            #expect(Support.normalised(routed.jsonValue()) == (try Support.normalised(Support.parse(inRoom).value())))
        }

        /// A start whose method needs parameters it lacks is `incomplete` and keeps its members, so the
        /// state machine can answer it instead of the event vanishing; an unknown method is kept too.
        @Test func startWithoutSasParametersIsIncompleteAndUnknownMethodIsKept() throws {
            // Arrange
            let sas = #"{"transaction_id":"t","from_device":"D","method":"m.sas.v1","hashes":["sha256"]}"#
            let reciprocate = #"{"transaction_id":"t","from_device":"D","method":"m.reciprocate.v1"}"#
            let future = #"{"transaction_id":"t","from_device":"D","method":"org.example.method","blob":[1]}"#

            // Act
            let results = try [sas, reciprocate, future].map { try VerificationContent(type: .start, json: Support.parse($0)) }

            // Assert
            let methods = results.map { content -> StartMethod? in
                guard case .start(let start) = content.body else { return nil }
                return start.method
            }
            #expect(methods == [.incomplete(method: "m.sas.v1"), .incomplete(method: "m.reciprocate.v1"), .unknown("org.example.method")])
            #expect(results[0].extensions["hashes"] != nil)
            #expect(results[2].extensions["blob"] != nil)
            let texts = [sas, reciprocate, future]
            #expect(try zip(results, texts).allSatisfy { Support.normalised($0.jsonValue()) == (try Support.normalised(Support.parse($1).value())) })
        }

        /// A cancellation whose code is missing, a number or null still decodes, keeps which of those it
        /// was, and re-encodes to exactly the members it was received with; only the consumer maps it to
        /// `m.unknown`.
        @Test func cancelWithMissingOrMistypedCodeReencodesByteIdentically() throws {
            // Arrange
            let missing = #"{"transaction_id":"t","reason":"gone"}"#
            let number = #"{"transaction_id":"t","code":5,"reason":"gone"}"#
            let null = #"{"transaction_id":"t","code":null}"#
            let known = #"{"transaction_id":"t","code":"m.timeout"}"#

            // Act
            let results = try [missing, number, null, known].map {
                try VerificationContent(type: .cancel, json: Support.parse($0))
            }

            // Assert
            let codes = results.map { content -> VerificationCancelCodeField? in
                guard case .cancel(let cancel) = content.body else { return nil }
                return cancel.code
            }
            #expect(codes.map { $0.map(\.resolved) } == [.unknown("m.unknown"), .unknown("m.unknown"), .unknown("m.unknown"), .timeout])
            #expect(codes[0] == .absent)
            #expect(codes[3] == .present(.timeout))
            let encoded = results.map { String(decoding: $0.jsonValue().encoded(), as: UTF8.self) }
            #expect(encoded == [missing, number, null, known])
        }

        /// A QR-code reciprocate start carries its secret, and the in-room request carries the target user.
        @Test func reciprocateStartAndInRoomRequestDecodeTheirFields() throws {
            // Arrange
            let reciprocate = #"{"transaction_id":"t","from_device":"D","method":"m.reciprocate.v1","secret":"c2VjcmV0"}"#
            let request = #"{"msgtype":"m.key.verification.request","body":"verify","from_device":"D","methods":["m.sas.v1","m.qr_code.show.v1","org.example"],"to":"@bob:a"}"#

            // Act
            let start = try VerificationContent(type: .start, json: Support.parse(reciprocate))
            let message = try RoomMessageContent(json: Support.parse(request))

            // Assert
            guard case .start(let value) = start.body, case .keyVerificationRequest(let inRoom) = message.kind else {
                Issue.record("unexpected content \(start.body) \(message.kind)")
                return
            }
            #expect(value.method == .reciprocateV1(secret: "c2VjcmV0"))
            #expect(inRoom.methods == [.sasV1, .qrCodeShowV1, .unknown("org.example")])
            #expect(inRoom.to.rawValue == "@bob:a")
            #expect(Support.normalised(message.jsonValue()) == (try Support.normalised(Support.parse(request).value())))
        }
    }
}
