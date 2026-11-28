@testable import FabricCallMedia
import FabricVoIP
import Synchronization
import Testing

/// The capture authoriser's three policies (ES 1.6.6, E5, V7, V8) over a table of system facts, so every branch
/// runs without a device or a prompt.
@Suite struct CaptureAuthorizerTests {
    /// The automated policy narrows device plans to receive-only audio and no video, keeps synthetic video, and
    /// never asks the system anything, so no automated run can raise a TCC prompt.
    @Test func automatedPolicyNarrowsDevicePlansWithoutAskingTheSystem() async throws {
        // Arrange
        let access = TableAccess(presence: .present, authorization: .notDetermined, answer: .granted)
        let authorizer = CaptureAuthorizer(policy: .neverRequest, access: access)
        let plans = [
            CapturePlan(audio: .microphone, video: .camera(.systemDefault)),
            CapturePlan(audio: .microphone, video: .screen(ScreenShareSelection(contentID: "picked"))),
            CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter)),
        ]

        // Act
        var resolved: [CapturePlan] = []
        for plan in plans {
            resolved.append(try await authorizer.resolve(plan))
        }

        // Assert
        #expect(
            resolved == [
                CapturePlan(audio: .receiveOnly, video: .none), CapturePlan(audio: .receiveOnly, video: .none),
                CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter)),
            ])
        #expect(access.queries.isEmpty)
    }

    /// The stand-in feed's policy keeps the microphone (the silent device's tone), turns a camera into the frame counter's
    /// frames and a picked screen into the drawn bright window, and never asks the system anything, so a look sees a
    /// call's video and a shared screen on one Mac without a device or a prompt (A13, A52, C-293).
    /// Mistake: a camera or a screen narrowed to no video under the stand-in feed; the system asked.
    @Test func standInFeedPolicyDrawsTheCameraAndTheScreenWithoutAskingTheSystem() async throws {
        // Arrange
        let access = TableAccess(presence: .present, authorization: .notDetermined, answer: .granted)
        let authorizer = CaptureAuthorizer(policy: .standInFeed, access: access)
        let plans = [
            CapturePlan(audio: .microphone, video: .camera(.systemDefault)),
            CapturePlan(audio: .microphone, video: .screen(ScreenShareSelection(contentID: "stand-in"))),
            CapturePlan(audio: .receiveOnly, video: .none),
        ]

        // Act
        var resolved: [CapturePlan] = []
        for plan in plans {
            resolved.append(try await authorizer.resolve(plan))
        }

        // Assert
        #expect(
            resolved == [
                CapturePlan(audio: .microphone, video: .synthetic(.frameCounter)), CapturePlan(audio: .microphone, video: .synthetic(.sharedScreen)),
                CapturePlan(audio: .receiveOnly, video: .none),
            ])
        #expect(access.queries.isEmpty)
        #expect(!CallMediaConfiguration.standInFeed.opensSystemDevices)
    }

    /// The suite bundle's policy keeps the microphone, which its silent audio device records as a tone, narrows a
    /// camera or a screen to no video, keeps synthetic video, and never asks the system anything.
    @Test func syntheticMicrophonePolicyKeepsTheMicrophoneWithoutAskingTheSystem() async throws {
        // Arrange
        let access = TableAccess(presence: .present, authorization: .notDetermined, answer: .granted)
        let authorizer = CaptureAuthorizer(policy: .syntheticMicrophone, access: access)
        let plans = [
            CapturePlan(audio: .microphone, video: .camera(.systemDefault)),
            CapturePlan(audio: .microphone, video: .screen(ScreenShareSelection(contentID: "picked"))),
            CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter)),
        ]

        // Act
        var resolved: [CapturePlan] = []
        for plan in plans {
            resolved.append(try await authorizer.resolve(plan))
        }

        // Assert
        #expect(
            resolved == [
                CapturePlan(audio: .microphone, video: .none), CapturePlan(audio: .microphone, video: .none),
                CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter)),
            ])
        #expect(access.queries.isEmpty)
    }

    /// A denied microphone fails as a microphone permission problem, never as a camera or network one (V8).
    @Test func deniedMicrophoneFailsAsMicrophonePermissionDenied() async {
        // Arrange
        let access = TableAccess(presence: .present, authorization: .denied, answer: .granted)
        let authorizer = CaptureAuthorizer(policy: .requestWhenNeeded, access: access)

        // Act
        let failure = await #expect(throws: CallMediaFailure.self) {
            try await authorizer.resolve(CapturePlan(audio: .microphone, video: .none))
        }

        // Assert
        #expect(failure == .permissionDenied(.microphone))
        #expect(access.queries == [.presence(.microphone), .authorization(.microphone)])
    }

    /// A camera the user has not decided on is requested once and the plan is kept when access is granted.
    @Test func undeterminedCameraIsRequestedOnceAndKeptWhenGranted() async throws {
        // Arrange
        let access = TableAccess(presence: .present, authorization: .notDetermined, answer: .granted)
        let authorizer = CaptureAuthorizer(policy: .requestWhenNeeded, access: access)
        let plan = CapturePlan(audio: .receiveOnly, video: .camera(.pinned(uniqueID: "cam-1")))

        // Act
        let resolved = try await authorizer.resolve(plan)

        // Assert
        #expect(resolved == plan)
        #expect(access.queries == [.presence(.camera), .authorization(.camera), .request(.camera)])
    }

    /// A screen plan is kept as it is with nothing asked of the system: screen-recording access is neither
    /// preflighted nor requested (CR-W14-17 (1)); ScreenCaptureKit reports a refusal when capture starts.
    @Test func screenPlanIsKeptWithoutPreflightOrRequest() async throws {
        // Arrange
        let access = TableAccess(presence: .present, authorization: .denied, answer: .denied)
        let authorizer = CaptureAuthorizer(policy: .requestWhenNeeded, access: access)
        let plan = CapturePlan(audio: .receiveOnly, video: .screen(ScreenShareSelection(contentID: "window")))

        // Act
        let resolved = try await authorizer.resolve(plan)

        // Assert
        #expect(resolved == plan)
        #expect(access.queries.isEmpty)
    }

    /// With no camera connected the plan fails as `noDevice` before any status is read or prompt shown.
    @Test func missingCameraFailsAsNoDeviceBeforeAnyPrompt() async {
        // Arrange
        let access = TableAccess(presence: .absent, authorization: .notDetermined, answer: .granted)
        let authorizer = CaptureAuthorizer(policy: .requestWhenNeeded, access: access)

        // Act
        let failure = await #expect(throws: CallMediaFailure.self) {
            try await authorizer.resolve(CapturePlan(audio: .receiveOnly, video: .camera(.systemDefault)))
        }

        // Assert
        #expect(failure == .noDevice(.camera))
        #expect(access.queries == [.presence(.camera)])
    }
}

/// Fixed system facts that record every question asked.
private final class TableAccess: CaptureAccessProvider {
    /// Every device's presence.
    private let presence: DevicePresence
    /// Every device's status.
    private let authorization: CaptureAuthorization
    /// The answer to every prompt.
    private let answer: AccessAnswer
    /// The questions asked, in order.
    private let asked = Mutex<[AccessQuery]>([])

    /// Facts answering every kind alike.
    init(presence: DevicePresence, authorization: CaptureAuthorization, answer: AccessAnswer) {
        self.presence = presence
        self.authorization = authorization
        self.answer = answer
    }

    /// The questions asked so far.
    var queries: [AccessQuery] {
        asked.withLock { $0 }
    }

    /// Records and answers a presence question.
    func presence(of device: CaptureDevice) -> DevicePresence {
        asked.withLock { $0.append(.presence(device)) }
        return presence
    }

    /// Records and answers a status question.
    func authorization(for device: CaptureDevice) -> CaptureAuthorization {
        asked.withLock { $0.append(.authorization(device)) }
        return authorization
    }

    /// Records and answers a prompt.
    func requestAccess(for device: CaptureDevice) async -> AccessAnswer {
        asked.withLock { $0.append(.request(device)) }
        return answer
    }
}

/// One question the authoriser asked the system.
private enum AccessQuery: Sendable, Equatable {
    /// Whether a device exists.
    case presence(CaptureDevice)
    /// The status.
    case authorization(CaptureDevice)
    /// A prompt.
    case request(CaptureDevice)
}
