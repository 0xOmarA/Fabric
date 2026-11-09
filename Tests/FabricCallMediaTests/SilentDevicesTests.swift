@testable import FabricCallMedia
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricVoIP
import Foundation
import Synchronization
import Testing

/// No test opens the Mac's call devices (ES 1.6.6, E5): a test engine plays and records through the silent audio
/// device, and an engine pointed at the Mac's devices in a test process refuses every call before it asks for access
/// or creates a factory (`SystemDeviceGate`). The gate's rule is checked on bundles made in the scratch folder: only an
/// application bundle without the suite key may open the Mac's devices.
@MainActor
@Suite(.scratchDirectory) struct SilentDevicesTests {
    /// Receive-only audio and no video: the plan that needs no capture device at all.
    private static let listenOnly = CapturePlan(audio: .receiveOnly, video: .none)

    /// An engine configured for the Mac's devices, as the shipping app's is, refuses a call in this test process with
    /// `deviceUnavailable(.microphone)`: it asks the system nothing, creates no factory, and a ring's prewarm creates
    /// none either.
    @Test func engineForTheMacsDevicesRefusesEveryCallInATestProcess() async {
        // Arrange
        let access = AskedAccess()
        let engine = WebRTCCallEngine(configuration: .app, time: ManualTimeSource().timeSource, access: access)
        let voice = CapturePlan(audio: .microphone, video: .none)

        // Act
        engine.prewarm()
        let afterPrewarm = engine.audioDevices()
        let listening = await #expect(throws: CallMediaFailure.self) {
            try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.listenOnly))
        }
        let calling = await #expect(throws: CallMediaFailure.self) {
            try await engine.prepare(MediaSessionRequest(iceServers: [], capture: voice))
        }

        // Assert
        #expect(afterPrewarm == .noFactory)
        #expect(listening == .deviceUnavailable(.microphone))
        #expect(calling == .deviceUnavailable(.microphone))
        #expect(access.asked == 0)
        #expect(engine.audioDevices() == .noFactory)
        #expect(engine.resources() == .idle)
    }

    /// A test engine's factory plays and records through the silent device, which has played and recorded nothing
    /// before any audio flows.
    @Test func automatedEnginePlaysThroughTheSilentDevice() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)

        // Act
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.listenOnly))
        let devices = engine.audioDevices()
        await engine.end(session)

        // Assert
        #expect(devices == .silent(SilentAudioReading()))
    }

    /// Only an application bundle without the suite key may open the Mac's devices: a suite bundle, a folder that is no
    /// application bundle and this test runner's own main bundle are refused.
    @Test func onlyTheShippingAppMayOpenTheMacsDevices() throws {
        // Arrange
        let shipping = try Self.bundle(named: "Fabric.app", info: ["CFBundleIdentifier": "app.fabric.mac"])
        let suite = try Self.bundle(
            named: "Suite.app", info: ["CFBundleIdentifier": "app.fabric.mac", SystemDeviceGate.suiteKey: "gui"])
        let plain = try Self.bundle(named: "Fabric.bundle", info: ["CFBundleIdentifier": "app.fabric.mac"])

        // Act
        let standings = [shipping, suite, plain, Bundle.main].map(SystemDeviceGate.standing(of:))

        // Assert
        #expect(standings == [.allowed, .refused, .refused, .refused])
    }

    /// The tone the silent device records joins from one tick to the next without a jump, and starts at zero.
    @Test func recordedToneJoinsAcrossTicks() {
        // Arrange
        let frames = SilentAudioDevice.framesPerTick

        // Act
        let whole = SilentAudioDevice.tone(from: 0, count: 2 * frames)
        let ticks = SilentAudioDevice.tone(from: 0, count: frames) + SilentAudioDevice.tone(from: frames, count: frames)

        // Assert
        #expect(ticks == whole)
        #expect(whole.first == 0)
        #expect(whole.contains { $0 != 0 })
    }

    /// A bundle folder `name` in the scratch folder whose `Info.plist` holds `info`.
    private static func bundle(named name: String, info: [String: String]) throws -> Bundle {
        let folder = try TestScratch.newFolder(named: "bundles").appending(path: name, directoryHint: .isDirectory)
        let contents = folder.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appending(path: "Info.plist"))
        return try #require(Bundle(url: folder))
    }
}

/// Capture access that counts every question and grants everything, so a refusal before it shows as no question.
private final class AskedAccess: CaptureAccessProvider {
    /// Questions asked.
    private let count = Mutex(0)

    /// No question yet.
    init() {}

    /// The number of questions asked so far.
    var asked: Int {
        count.withLock { $0 }
    }

    /// Counts and answers present.
    func presence(of device: CaptureDevice) -> DevicePresence {
        count.withLock { $0 += 1 }
        return .present
    }

    /// Counts and answers authorised.
    func authorization(for device: CaptureDevice) -> CaptureAuthorization {
        count.withLock { $0 += 1 }
        return .authorized
    }

    /// Counts and grants.
    func requestAccess(for device: CaptureDevice) async -> AccessAnswer {
        count.withLock { $0 += 1 }
        return .granted
    }
}
