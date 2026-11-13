import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Verifying this Mac with another client of the account, through the app as it ships, on tuwunel and on Synapse, in
/// every way a client may go on after a request (the owner's report of 13 November: Element accepted, Fabric never
/// followed, and Element timed out). The other client is a security peer playing the spec's side over real to-device
/// messages (`OtherClientVerification`, vodozemac's SAS and MACs, the cross-signing keys sent and never the backup key).
/// In every way: at most one request reaches the other client, the flow shows in one sheet from start to end, the
/// Mac's `done` reaches the other client after its MAC and its secret requests after its `done`, the flow ends
/// verified, and the server lists the Mac signed by the account's self-signing key.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OtherDeviceVerificationCapabilityTests {
    /// How the other client goes on.
    enum Way: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The Mac asks; the other client answers ready and starts SAS itself; the Mac accepts without a click.
        case otherClientStarts
        /// The Mac asks; the other client answers ready offering to show a QR code and waits; the user picks Compare
        /// Emoji and the Mac starts SAS, which the other client accepts.
        case otherClientShowsCodeAndMacStarts
        /// The Mac asks; the other client answers ready with SAS only; the Mac starts it and the other client accepts.
        case macStartsOtherClientAccepts
        /// The Mac asks; the other client answers ready; both start SAS at once, and the spec's tie rule keeps the start
        /// of the device with the smaller ID.
        case bothStartAtOnce
        /// The other client asks first (a "verify this new login" prompt); the user accepts and the other client starts.
        case otherClientAsksFirst

        /// The case's name in results.
        var testDescription: String { rawValue }
    }

    /// The methods a client offers that can show and scan a QR code and compare emoji.
    static let allMethods = ["m.sas.v1", "m.qr_code.show.v1", "m.qr_code.scan.v1", "m.reciprocate.v1"]

    /// Each way ends verified in one sheet, with one request at most, every message in order, and the Mac signed at the
    /// server.
    @Test(arguments: Way.allCases, HomeserverKind.allCases)
    func verifyingThisMacWithAnotherClientEndsVerifiedInOneSheet(_ way: Way, on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice)
            let identity = try await phone.publishIdentity()
            let phoneKey = try await phone.deviceKey()
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let window = try app.window
            try await app.settle("Verify This Mac shown after the sign-in") { window.firstRun?.controller?.step == .verify }
            let pages = try #require(window.firstRun?.controller)
            let mac = try app.device
            _ = try await phone.nio.peer.send("ext_ei_nio_track", ["user": .string(alice.userID.rawValue)])
            let other = OtherClientVerification(peer: phone, mac: mac)
            @MainActor func next(_ type: String) async throws -> JSONView {
                try await app.settle("the Mac's \(type) at the other client", untilAsync: { @MainActor in
                    try? await other.read()
                    return !other.pending(type).isEmpty
                })
                let taken = other.take(type)
                return try #require(taken)
            }

            // Act
            if way == .otherClientAsksFirst {
                try await other.request(methods: Self.allMethods, at: try await OtherClientVerification.serverMilliseconds(scenario.server, as: alice))
                let sheet = try await app.settle(sheet: "the other client's request") { $0 == .incomingRequest }
                await app.press(.accept, on: sheet)
                _ = try await next("m.key.verification.ready")
                try await other.startSas()
            } else {
                await app.act { pages.perform(.verifyWithAnotherDevice) }
                try other.adopt(try await next("m.key.verification.request"))
                try await app.settle(sheet: "the sheet waiting for the other client") { $0 == .waitingForPeer }
                let methods = way == .otherClientShowsCodeAndMacStarts ? ["m.sas.v1", "m.qr_code.show.v1", "m.reciprocate.v1"] : ["m.sas.v1"]
                try await other.ready(methods: methods)
                switch way {
                case .otherClientStarts:
                    try await other.startSas()
                case .otherClientShowsCodeAndMacStarts, .macStartsOtherClientAccepts, .bothStartAtOnce:
                    let sheet = try await app.settle(sheet: "the sheet's choice") { if case .choosingMethod = $0 { true } else { false } }
                    await app.press(.startSas, on: sheet)
                    if way == .bothStartAtOnce {
                        try await other.startSas()
                    }
                case .otherClientAsksFirst:
                    break
                }
            }
            let peerWins = way == .otherClientStarts || way == .otherClientAsksFirst
                || (way == .bothStartAtOnce && phone.device.rawValue < mac.rawValue)
            let numbers: [Int]
            if peerWins {
                other.keepAccept(try await next("m.key.verification.accept"))
                try await other.sendKey()
                numbers = try await other.takeMacKey(try await next("m.key.verification.key"))
            } else {
                try await other.acceptStart(try await next("m.key.verification.start"))
                numbers = try await other.takeMacKey(try await next("m.key.verification.key"))
                try await other.sendKey()
            }
            let comparing = try await app.settle(sheet: "the numbers to compare") { if case .comparing = $0 { true } else { false } }
            guard case .comparing(let shown) = comparing.state.step else {
                Issue.record("the sheet does not compare: \(comparing.state.step)")
                return
            }
            try await other.sendMac(deviceKey: phoneKey, master: identity.master)
            try await app.settleTheirMac(on: comparing)
            await app.press(.confirmSas, on: comparing)
            let macMac = try await next("m.key.verification.mac")
            let macDeviceKey = try #require(try await scenario.server.publishedKeys(of: alice.userID, device: mac, as: alice).deviceKey)
            let macAccepted = try await other.accepts(macMac, macDeviceKey: macDeviceKey, master: identity.master)
            _ = try await next("m.key.verification.done")
            try await other.done()
            try await app.settle("the Mac's secret requests at the other client", untilAsync: { @MainActor in
                try? await other.read()
                return other.pending("m.secret.request").count >= 3
            })
            let asked = try await other.answerCrossSigningRequests()
            let ended = try await app.settle(sheet: "the flow verified") { Self.verified($0) }
            try await app.settle("the server listing the Mac signed", untilAsync: {
                (try? await scenario.server.publishedKeys(of: alice.userID, device: mac, as: alice).deviceSignatures)?.contains("ed25519:\(identity.selfSigning)") == true
            })
            let surfaces = window.statistics.verificationSheets
            let arrivals = other.arrivals

            // Assert
            #expect(other.requests == (way == .otherClientAsksFirst ? 0 : 1), "requests from the Mac: \(other.requests)")
            #expect(shown.numbers == numbers, "the sheet's numbers \(shown.numbers), the other client's \(numbers)")
            #expect(macAccepted)
            #expect(Set(asked).isSuperset(of: ["m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing"]))
            #expect(Self.verified(ended.state.step))
            #expect(surfaces == 1, "verification surfaces shown: \(surfaces)")
            let macIndex = try #require(arrivals.firstIndex(of: "m.key.verification.mac"))
            let doneIndex = try #require(arrivals.firstIndex(of: "m.key.verification.done"))
            let firstSecret = try #require(arrivals.firstIndex(of: "m.secret.request"))
            #expect(macIndex < doneIndex && doneIndex < firstSecret, "arrival order: \(arrivals)")
        }
    }

    /// The first-run request is accepted by the other client (ready) and then left; the user closes the sheet, which
    /// cancels it there (`m.user`), skips Verify This Mac, and later presses Settings › Verify This Mac…: one fresh
    /// request reaches the other client and the verification it starts ends verified, the Mac signed at the server.
    @Test(arguments: HomeserverKind.allCases)
    func anAbandonedRequestClosedThenSettingsAsksAfreshAndEndsVerified(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice)
            let identity = try await phone.publishIdentity()
            let phoneKey = try await phone.deviceKey()
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let window = try app.window
            try await app.settle("Verify This Mac shown after the sign-in") { window.firstRun?.controller?.step == .verify }
            let pages = try #require(window.firstRun?.controller)
            let mac = try app.device
            _ = try await phone.nio.peer.send("ext_ei_nio_track", ["user": .string(alice.userID.rawValue)])
            let abandoned = OtherClientVerification(peer: phone, mac: mac)
            await app.act { pages.perform(.verifyWithAnotherDevice) }
            try abandoned.adopt(try await Self.next("m.key.verification.request", at: abandoned, app: app))
            try await abandoned.ready(methods: ["m.sas.v1"])
            let accepted = try await app.settle(sheet: "the sheet's choice after the other client accepted") { if case .choosingMethod = $0 { true } else { false } }

            // Act
            await app.press(.cancel, on: accepted)
            let cancel = try await Self.next("m.key.verification.cancel", at: abandoned, app: app)
            await app.act { pages.perform(.skipStep) }
            let started = try await app.perform(.startVerification(.ownDevices))
            let fresh = OtherClientVerification(peer: phone, mac: mac)
            try fresh.adopt(try await Self.next("m.key.verification.request", at: fresh, app: app))
            let ended = try await Self.compareAndFinish(app: app, other: fresh, scenario: scenario, alice: alice, identity: identity, phoneKey: phoneKey, mac: mac)

            // Assert
            #expect(try cancel.decode(String.self, at: "code") == "m.user")
            #expect(started.succeeded)
            #expect(fresh.txn != abandoned.txn)
            #expect(fresh.requests == 1)
            #expect(Self.verified(ended))
        }
    }

    /// The first-run request is accepted by the other client and left open when the app quits; it is cancelled at the other
    /// client (`m.user`) exactly once, by the quit or by the relaunched app, never twice; Settings › Verify This Mac… then
    /// sends one fresh request that ends verified, the Mac signed at the server.
    @Test(arguments: HomeserverKind.allCases)
    func aRequestLeftOpenAtQuitIsCancelledAtRelaunchAndSettingsAsksAfresh(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice)
            let identity = try await phone.publishIdentity()
            let phoneKey = try await phone.deviceKey()
            let first = try await scenario.launchApp()
            _ = try await first.signIn(alice)
            let window = try first.window
            try await first.settle("Verify This Mac shown after the sign-in") { window.firstRun?.controller?.step == .verify }
            let pages = try #require(window.firstRun?.controller)
            let mac = try first.device
            _ = try await phone.nio.peer.send("ext_ei_nio_track", ["user": .string(alice.userID.rawValue)])
            let leftOpen = OtherClientVerification(peer: phone, mac: mac)
            await first.act { pages.perform(.verifyWithAnotherDevice) }
            try leftOpen.adopt(try await Self.next("m.key.verification.request", at: leftOpen, app: first))
            try await leftOpen.ready(methods: ["m.sas.v1"])
            _ = try await first.settle(sheet: "the sheet's choice after the other client accepted") { if case .choosingMethod = $0 { true } else { false } }
            try await first.quit()

            // Act
            let app = try await scenario.relaunch(after: first)
            let cancel = try await Self.next("m.key.verification.cancel", at: leftOpen, app: app)
            let started = try await app.perform(.startVerification(.ownDevices))
            let fresh = OtherClientVerification(peer: phone, mac: mac)
            try fresh.adopt(try await Self.next("m.key.verification.request", at: fresh, app: app))
            let ended = try await Self.compareAndFinish(app: app, other: fresh, scenario: scenario, alice: alice, identity: identity, phoneKey: phoneKey, mac: mac)
            try await leftOpen.read()
            let cancels = OtherClientVerification.count("m.key.verification.cancel", of: leftOpen.txn, in: leftOpen.drained + fresh.drained)

            // Assert
            #expect(try cancel.decode(String.self, at: "code") == "m.user")
            #expect(cancels == 1, "cancels of the request left open at the other client: \(cancels)")
            #expect(started.succeeded)
            #expect(fresh.txn != leftOpen.txn)
            #expect(fresh.requests == 1)
            #expect(Self.verified(ended))
        }
    }

    /// Waits for the Mac's next message of `type` at `other`; its content.
    static func next(_ type: String, at other: OtherClientVerification, app: CapabilityApp) async throws -> JSONView {
        try await app.settle("the Mac's \(type) at the other client", untilAsync: { @MainActor in
            try? await other.read()
            return !other.pending(type).isEmpty
        })
        let taken = other.take(type)
        return try #require(taken)
    }

    /// The other client answers the adopted request ready with SAS, the user picks Compare Emoji, the other client
    /// accepts, the numbers match, both MACs check, both send done and the other client sends the cross-signing keys;
    /// returns the sheet's last screen once the server lists the Mac signed by the self-signing key.
    static func compareAndFinish(
        app: CapabilityApp, other: OtherClientVerification, scenario: CapabilityScenario, alice: TestAccount, identity: PublishedIdentity,
        phoneKey: String, mac: DeviceId
    ) async throws -> VerificationStep {
        try await other.ready(methods: ["m.sas.v1"])
        let choosing = try await app.settle(sheet: "the sheet's choice") { if case .choosingMethod = $0 { true } else { false } }
        await app.press(.startSas, on: choosing)
        try await other.acceptStart(try await next("m.key.verification.start", at: other, app: app))
        _ = try await other.takeMacKey(try await next("m.key.verification.key", at: other, app: app))
        try await other.sendKey()
        let comparing = try await app.settle(sheet: "the numbers to compare") { if case .comparing = $0 { true } else { false } }
        try await other.sendMac(deviceKey: phoneKey, master: identity.master)
        try await app.settleTheirMac(on: comparing)
        await app.press(.confirmSas, on: comparing)
        _ = try await next("m.key.verification.mac", at: other, app: app)
        _ = try await next("m.key.verification.done", at: other, app: app)
        try await other.done()
        try await app.settle("the Mac's secret requests at the other client", untilAsync: { @MainActor in
            try? await other.read()
            return other.pending("m.secret.request").count >= 3
        })
        _ = try await other.answerCrossSigningRequests()
        let ended = try await app.settle(sheet: "the flow verified") { Self.verified($0) }
        try await app.settle("the server listing the Mac signed", untilAsync: {
            (try? await scenario.server.publishedKeys(of: alice.userID, device: mac, as: alice).deviceSignatures)?.contains("ed25519:\(identity.selfSigning)") == true
        })
        return ended.state.step
    }

    /// Whether `step` is a verified end, with or without every secret.
    static func verified(_ step: VerificationStep) -> Bool {
        guard case .finished(let result) = step else {
            return false
        }
        switch result {
        case .verified, .verifiedWithoutSecrets: return true
        case .cancelled, .timedOut, .failed: return false
        }
    }
}
