import FabricCore
import FabricE2EE
import FabricProtocol
import FabricRuntime
import FabricTestScratchTesting
import Testing

/// The key sharing policy through the production composition (EI 1.18, 1.34; owner decision 15; spec
/// `end_to_end_encryption.md`, "Clients SHOULD NOT send encrypted to-device messages, such as room keys ... to
/// non-cross-signed devices by default"; the A44 repair R177): `setSharingPolicy` is submitted through the inbox
/// submitter of the account runtime `ProcessRuntime` started and imported by its importer, and the next share is
/// planned by the encryption service the runtime's `OwnerAssembly` composed. Bob publishes no cross-signing identity
/// and his phone has an Olm session, so only the policy decides whether the phone gets the room key: the loose policy
/// shares with it, and the default and `crossSignedOnly` withhold the key with `m.unverified`.
@Suite(.scratchDirectory)
struct SharingPolicyRuntimeTests {
    /// The room every case shares in.
    static let room = try! RoomId("!policy:fabric.test")
    /// The room a case overrides.
    static let overridden = try! RoomId("!override:fabric.test")
    /// The recipient.
    static let bob = try! UserId("@bob:fabric.test")
    /// Bob's only device.
    static let phone = try! DeviceId("BOBPHONE")

    /// The account loosens the policy and the next share gives Bob's phone the key; it then sets `crossSignedOnly`
    /// and the next share withholds the key from the phone with `m.unverified`.
    @Test func setSharingPolicyAppliesCrossSignedOnlyToTheNextSend() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make()
        let account = try await unit.signIn()
        let launch = try await PolicyLaunch.start(unit, account: account)
        try await launch.seed(rooms: [Self.room], peer: Self.bob, device: Self.phone)
        try await launch.set(.account(.crossSignedOrIdentityless))
        let loose = try await launch.prepare(Self.room)

        // Act
        try await launch.set(.account(.crossSignedOnly))
        let tightened = try await launch.prepare(Self.room)
        await launch.quit()

        // Assert
        #expect(loose == .allDevices)
        #expect(tightened == .withheldFrom([WithheldDevice(user: Self.bob, target: .device(Self.phone), code: .unverified)]))
    }

    /// The account's loose choice and one room's `crossSignedOnly` override, set in one launch, still apply after the app
    /// quits and launches again: the next share in the room without an override gives the phone the key, and the next
    /// share in the overridden room withholds it.
    @Test func sharingPolicySurvivesRelaunch() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make()
        let account = try await unit.signIn()
        let first = try await PolicyLaunch.start(unit, account: account)
        try await first.seed(rooms: [Self.room, Self.overridden], peer: Self.bob, device: Self.phone)
        try await first.set(.account(.crossSignedOrIdentityless))
        try await first.set(.roomOverride(Self.overridden, .crossSignedOnly))
        await first.quit()

        // Act
        let second = try await PolicyLaunch.start(unit, account: account)
        let followingTheAccount = try await second.prepare(Self.room)
        let followingTheOverride = try await second.prepare(Self.overridden)
        await second.quit()

        // Assert
        #expect(followingTheAccount == .allDevices)
        #expect(followingTheOverride == .withheldFrom([WithheldDevice(user: Self.bob, target: .device(Self.phone), code: .unverified)]))
    }
}
