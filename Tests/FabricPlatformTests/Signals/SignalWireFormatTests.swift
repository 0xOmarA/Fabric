import FabricCore
import FabricPlatform
import FabricStore
import Testing

/// The wire format of the cross-process signals (backbone 2.5): every case round-trips with its account and sender,
/// another channel's or a foreign post is not a signal, and a damaged object is refused rather than misread.
struct SignalWireFormatTests {
    /// Every `ProcessSignal` case, account-scoped ones with their key, encodes to a name under the namespace and
    /// decodes to the same signal and sender.
    @Test func everySignalRoundTripsWithItsAccountAndSender() throws {
        // Arrange
        let namespace = Channel.tests.bundleIdentifier
        let format = SignalWireFormat(namespace: namespace)
        let sender = try SignalSender(token: "0123456789abcdef")
        let signals = try SignalSamples.all()

        // Act
        let wires = signals.map { format.encode($0, from: sender) }
        let decoded = wires.map { format.decode(name: $0.name, object: $0.object) }

        // Assert
        #expect(decoded == signals.map { SignalDecoding.signal($0, from: sender) })
        #expect(wires.map(\.name) == [
            "storeCommitted", "commandsSubmitted", "yieldRequested", "ownershipReleased", "accountsChanged", "agentStatusChanged",
            "activationRequested", "sealingAccessRequested", "logExportRequested", "agentAccessChanged", "logExportWritten", "quitRequested",
        ].map { "\(namespace).signal.\($0)" })
        #expect(wires[0].object == "0123456789abcdef|" + SignalSamples.keyText)
        #expect(wires[4].object == "0123456789abcdef")
    }

    /// A post of either real channel (whose names are written out on purpose: a test process must never take the
    /// owner's app's signals), a name this build does not know and objects that are not of the format decode to no
    /// signal.
    @Test func foreignNamesAndDamagedObjectsAreNotSignals() throws {
        // Arrange
        let tests = SignalWireFormat(namespace: Channel.tests.bundleIdentifier)
        let release = SignalWireFormat(namespace: "app.fabric.mac")
        let development = SignalWireFormat(namespace: "app.fabric.mac.dev")
        let sender = try SignalSender(token: "0123456789abcdef")
        let releasePost = release.encode(.accountsChanged, from: sender)
        let developmentPost = development.encode(.accountsChanged, from: sender)
        let name = "\(Channel.tests.bundleIdentifier).signal.storeCommitted"

        // Act
        let readings = [
            tests.decode(name: releasePost.name, object: releasePost.object),
            tests.decode(name: developmentPost.name, object: developmentPost.object),
            release.decode(name: developmentPost.name, object: developmentPost.object),
            tests.decode(name: "\(Channel.tests.bundleIdentifier).signal.someFutureSignal", object: "0123456789abcdef"),
            tests.decode(name: name, object: "0123456789abcdef"),
            tests.decode(name: name, object: "0123456789abcdef|not-a-key"),
            tests.decode(name: name, object: "short|" + SignalSamples.keyText),
            tests.decode(name: "\(Channel.tests.bundleIdentifier).signal.accountsChanged", object: "0123456789abcdef|" + SignalSamples.keyText),
        ]

        // Assert
        #expect(readings == [.notASignal, .notASignal, .notASignal, .notASignal, .malformed, .malformed, .malformed, .malformed])
    }

    /// The names a process observes are exactly the encodings of the ten cases, so a newer build's case is never
    /// observed by an older process.
    @Test func observedNamesAreExactlyTheKnownCases() throws {
        // Arrange
        let format = SignalWireFormat(namespace: "test.namespace")
        let sender = SignalSender.random()

        // Act
        let observed = format.observedNames
        let encoded = try SignalSamples.all().map { format.encode($0, from: sender).name }

        // Assert
        #expect(observed == encoded)
        #expect(Set(observed).count == 12)
    }
}

/// One sample of every signal case.
enum SignalSamples {
    /// The account key of the samples.
    static let keyText = "00112233445566778899aabbccddeeff"

    /// Every case in declaration order, account-scoped ones naming `keyText`.
    static func all() throws -> [ProcessSignal] {
        let key = try AccountKey(keyText)
        return [
            .storeCommitted(key), .commandsSubmitted(key), .yieldRequested(key), .ownershipReleased(key), .accountsChanged, .agentStatusChanged,
            .activationRequested, .sealingAccessRequested(key), .logExportRequested, .agentAccessChanged, .logExportWritten, .quitRequested,
        ]
    }
}
