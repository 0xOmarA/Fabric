@testable import FabricAppRole
import FabricJSON
import FabricNotify
import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Synchronization
import Testing

/// The suite self-tests of the app role (backbone 1.4.1, ES-S2, CR-W12-88): which one `--self-test` names, and how the
/// media self-test's two steps decide its outcome: the checked-in ring sound is decoded for real, and the player step is
/// injected, so a sound that decodes but does not play fails it. The bundle's own runs, with the real player, are AA-P5's
/// main-executable leg and `bundledAppIsHardenedAndCallsStillWork`.
@Suite(.scratchDirectory)
struct SelfTestTests {
    /// The ring sound the bundle carries in `Contents/Resources/Sounds`.
    private static let ring = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Packaging/Sounds/fabric-ring.caf")

    /// No self-test is chosen by `.none`; every other choice chooses its own.
    @Test func eachChoiceSelectsItsOwnSelfTest() {
        // Arrange
        let choices: [SelfTestChoice] = [
            .none, .webrtc, .media, .deliveredNotifications, .removeNotifications, .notificationPermission, .requestNotificationPermission,
        ]

        // Act
        let selected = choices.map(SelfTest.init)

        // Assert
        #expect(selected == [nil, .webrtc, .media, .deliveredNotifications, .removeNotifications, .notificationPermission, .requestNotificationPermission])
    }

    /// The permission request may wait thirty minutes, for the owner to answer the system's prompt; every other
    /// self-test thirty seconds.
    @Test func onlyThePermissionRequestWaitsForAnAnswer() {
        // Arrange
        let tests: [SelfTest] = [.webrtc, .media, .deliveredNotifications, .removeNotifications, .notificationPermission, .requestNotificationPermission]

        // Act
        let bounds = tests.map(\.bound)

        // Assert
        #expect(bounds == [.seconds(30), .seconds(30), .seconds(30), .seconds(30), .seconds(30), .seconds(1800)])
    }

    /// The reading self-test never asks for the permission, so it can never show the system's prompt; the request
    /// asks once and then reads. Each passes with one `notificationPermission` line of what it read.
    @Test func onlyTheRequestSelfTestAsksForTheNotificationPermission() async {
        // Arrange
        let reading = NotificationPermissionReading(status: "notDetermined", alerts: "disabled", alertStyle: "none")
        let reader = RecordedPermission(reading)
        let requester = RecordedPermission(reading)
        let read = RecordedMilestones()
        let requested = RecordedMilestones()

        // Act
        let readStatus = await SelfTest.permission(asking: false, recording: read, check: reader)
        let requestStatus = await SelfTest.permission(asking: true, recording: requested, check: requester)

        // Assert
        #expect(reader.calls == ["read"])
        #expect(requester.calls == ["request", "read"])
        #expect([readStatus, requestStatus] == [EXIT_SUCCESS, EXIT_SUCCESS])
        #expect(read.milestones == [.notificationPermission(reading), .selfTest(.passed)])
        #expect(requested.milestones == [.notificationPermission(reading), .selfTest(.passed)])
    }

    /// The permission's report line has the members the acceptance runner reads before every notification row
    /// (`kit.Row.notification_permission`): `event` `notificationPermission`, `status`, `alerts` and `alertStyle`, and the
    /// Dock badge's setting `badge` (E11).
    @Test func thePermissionReportLineCarriesWhatTheRunnerReads() {
        // Arrange
        let milestone = LaunchMilestone.notificationPermission(
            NotificationPermissionReading(status: "authorized", alerts: "enabled", alertStyle: "banner", badge: "disabled"))

        // Act
        let line = milestone.json

        // Assert
        #expect(line == ["event": "notificationPermission", "status": "authorized", "alerts": "enabled", "alertStyle": "banner", "badge": "disabled"])
    }

    /// A bundle without the ring sound, and a "ring sound" that is no media at all, each fail the media self-test with
    /// `EXIT_FAILURE` and one `selfTest` failure naming why: the missing file, and for the text file the decoder's
    /// reason (AVFoundation cannot read its tracks, `MediaDecodeFailure.unreadable`, whose error text names the
    /// scratch file and so is matched by its case); the player, which would play anything, is never given either.
    @Test func mediaSelfTestFailsWithoutAPlayableSound() async throws {
        // Arrange
        let text = try TestScratch.newFolder(named: "not-media").appending(path: "fabric-ring.caf")
        try Data("not a sound".utf8).write(to: text)
        let missing = RecordedMilestones()
        let unplayable = RecordedMilestones()
        let played = PlayedFiles()
        let player: @Sendable (URL) async -> MediaPlaybackStart = { file in
            played.add(file)
            return .played(frames: 400_000, peak: 0.5)
        }

        // Act
        let missingStatus = await SelfTest.media(recording: missing, sound: nil, player: player)
        let unplayableStatus = await SelfTest.media(recording: unplayable, sound: text, player: player)

        // Assert
        #expect(missingStatus == EXIT_FAILURE)
        #expect(missing.milestones == [.selfTest(.failed("the bundle has no Sounds/fabric-ring.caf"))])
        #expect(unplayableStatus == EXIT_FAILURE)
        #expect(unplayable.milestones.count == 1)
        guard case .selfTest(.failed(let reason)) = unplayable.milestones.first else {
            Issue.record("the text file did not fail the self-test: \(unplayable.milestones)")
            return
        }
        #expect(reason.hasPrefix("unreadable("), "not the decoder's reason: \(reason)")
        #expect(played.files.isEmpty)
    }

    /// The ring sound decodes, but a player that refuses it fails the media self-test with `EXIT_FAILURE` and the
    /// player's reason: decoding alone does not show that the audio output loads.
    @Test func mediaSelfTestFailsWhenThePlayerRefusesADecodedSound() async {
        // Arrange
        let recording = RecordedMilestones()
        let reason = "the audio output refused the item"

        // Act
        let status = await SelfTest.media(recording: recording, sound: Self.ring) { _ in .refused(reason) }

        // Assert
        #expect(status == EXIT_FAILURE)
        #expect(recording.milestones == [.selfTest(.failed(reason))])
    }

    /// The ring sound decodes and the player plays it: the media self-test passes with `EXIT_SUCCESS`, the player
    /// given the ring sound itself.
    @Test func mediaSelfTestPassesWhenTheRingSoundDecodesAndPlays() async {
        // Arrange
        let recording = RecordedMilestones()
        let played = PlayedFiles()

        // Act
        let status = await SelfTest.media(recording: recording, sound: Self.ring) { file in
            played.add(file)
            return .played(frames: 400_000, peak: 0.5)
        }

        // Assert
        #expect(status == EXIT_SUCCESS)
        #expect(recording.milestones == [.selfTest(.passed)])
        #expect(played.files == [Self.ring])
    }
}

/// A permission check that answers `reading` and records which of its calls were made, in order.
private final class RecordedPermission: NotificationPermissionChecking {
    /// The reading it answers.
    private let reading: NotificationPermissionReading
    /// The calls so far.
    private let made = Mutex<[String]>([])

    /// A check answering `reading`.
    init(_ reading: NotificationPermissionReading) {
        self.reading = reading
    }

    /// Every call so far: `read` or `request`.
    var calls: [String] {
        made.withLock { $0 }
    }

    /// Records the read and answers the reading.
    func read() async -> NotificationPermissionReading {
        made.withLock { $0.append("read") }
        return reading
    }

    /// Records the request and answers that it was not granted.
    func request() async -> AuthorizationRequestOutcome {
        made.withLock { $0.append("request") }
        return .notGranted
    }
}

/// The files an injected player step was given, in order.
private final class PlayedFiles: Sendable {
    /// The files so far.
    private let given = Mutex<[URL]>([])

    /// Every file given so far.
    var files: [URL] {
        given.withLock { $0 }
    }

    /// Records `file`.
    func add(_ file: URL) {
        given.withLock { $0.append(file) }
    }
}
