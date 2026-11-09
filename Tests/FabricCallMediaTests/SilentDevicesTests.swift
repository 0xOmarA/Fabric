@testable import FabricCallMedia
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricVoIP
import AVFoundation
import Foundation
import ScreenCaptureKit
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
    /// `outsideTheBundledApp`, never a device's own failure: it asks the system nothing, creates no factory, and a
    /// ring's prewarm creates none either.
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
        #expect(listening == .outsideTheBundledApp)
        #expect(calling == .outsideTheBundledApp)
        #expect(access.asked == 0)
        #expect(engine.audioDevices() == .noFactory)
        #expect(engine.resources() == .idle)
    }

    /// An unbundled `swift run Fabric` (an executable in a build folder, which is no application bundle) is refused the
    /// Mac's devices like a test process, and its calls fail with the gate's own failure and log text, so the refusal
    /// never reads as a microphone, camera or permission fault.
    @Test func unbundledRunFailsAsOutsideTheBundledAppNeverAsADeviceFault() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "debug")
        try Data().write(to: folder.appending(path: "Fabric"))
        let unbundled = try #require(Bundle(url: folder))
        let engine = WebRTCCallEngine(configuration: .app, time: ManualTimeSource().timeSource, access: AskedAccess())
        let deviceFaults: [CallMediaFailure] = [CaptureKind.microphone, .camera, .screen].flatMap { kind in
            [.deviceUnavailable(kind), .noDevice(kind), .permissionDenied(kind)]
        }

        // Act
        let standing = SystemDeviceGate.standing(of: unbundled)
        let failure = await #expect(throws: CallMediaFailure.self) {
            try await engine.prepare(MediaSessionRequest(iceServers: [], capture: CapturePlan(audio: .microphone, video: .none)))
        }

        // Assert
        #expect(standing == .refused)
        #expect(failure == .outsideTheBundledApp)
        #expect(!deviceFaults.contains(.outsideTheBundledApp))
        #expect(SystemDeviceGate.refusal.hasPrefix("devices are available only in the bundled app"))
    }

    /// A test engine asks nothing and its screen picker is silent: a pick on it answers `unavailable` at once, shows no
    /// window, and leaves the picker inactive.
    @Test func silentPickerOfATestEngineAnswersEveryPickUnavailable() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let picker = try #require(engine.sharing.picker as? SilentContentSharingPicker)

        // Act
        let pick = await SystemScreenPicker(engine: engine).pick()

        // Assert
        #expect(pick == .unavailable)
        #expect(picker.presents == 1)
        #expect(!picker.isActive)
        #expect(engine.configuration == .automated)
    }

    /// The system's screen picker stands behind the gate: in this test process a present never reaches
    /// `SCContentSharingPicker` (a recording stand-in here), is counted as refused and tells the picker's observers it
    /// could not start, which answers a waiting pick `unavailable`; its activity never reaches the system's picker either.
    @Test func systemPickerRefusesEveryPresentInATestProcess() {
        // Arrange
        let system = RecordingSharingSystem()
        let gated = SystemContentSharingPicker(system: system)
        let observer = StartFailures()
        gated.add(observer)

        // Act
        gated.present()
        gated.isActive = true

        // Assert
        #expect(gated.devices == .refused)
        #expect(gated.refusedPresents == 1)
        #expect(observer.count == 1)
        #expect(gated.isActive)
        #expect(system.calls == [])
    }

    /// The capture access prompt stands behind the gate: in this test process it answers `denied` without reaching
    /// AVFoundation's prompt (a recording stand-in here).
    @Test func captureAccessPromptIsRefusedInATestProcess() async {
        // Arrange
        let prompts = Mutex<[String]>([])
        let access = SystemCaptureAccess { type in
            prompts.withLock { $0.append(type.rawValue) }
            return true
        }

        // Act
        let camera = await access.requestAccess(for: .camera)
        let microphone = await access.requestAccess(for: .microphone)

        // Assert
        #expect(access.devices == .refused)
        #expect(camera == .denied)
        #expect(microphone == .denied)
        #expect(prompts.withLock { $0 } == [])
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

/// The system's picker as a recording stand-in: every call it receives, in order.
@MainActor
private final class RecordingSharingSystem: ContentSharingPicking {
    /// The calls, by name.
    private(set) var calls: [String] = []

    /// Records the read.
    var isActive: Bool {
        get {
            calls.append("isActive")
            return false
        }
        set { calls.append("isActive = \(newValue)") }
    }

    /// Records the observer.
    func add(_ observer: any SCContentSharingPickerObserver) {
        calls.append("add")
    }

    /// Records the present.
    func present() {
        calls.append("present")
    }
}

/// A picker observer that counts the starts it heard failed.
private final class StartFailures: NSObject, SCContentSharingPickerObserver, Sendable {
    /// The failures so far.
    private let failures = Mutex(0)

    /// The number of failed starts heard.
    var count: Int {
        failures.withLock { $0 }
    }

    /// No pick is cancelled here.
    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {}

    /// No content is chosen here.
    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {}

    /// Counts the failed start.
    func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        failures.withLock { $0 += 1 }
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
