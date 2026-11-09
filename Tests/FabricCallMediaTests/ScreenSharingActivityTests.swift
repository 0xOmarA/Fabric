@testable import FabricCallMedia
import FabricCore
import FabricTestTime
import FabricVoIP
import ScreenCaptureKit
import Testing
import WebRTC

/// The system's screen picker's activity and the menu bar item's content changes (DESIGN.md 3.25.6, ES 1.6.6), over a
/// recording picker and recording streams: no picker is shown and no screen is captured, so nothing asks for
/// screen-recording access.
@MainActor
@Suite struct ScreenSharingActivityTests {
    /// A cancelled pick for other content while a share runs leaves the picker active for the running share; once the
    /// share stops the picker is inactive.
    @Test func cancelledPickKeepsThePickerActiveForTheRunningShare() async throws {
        // Arrange
        let rig = SharingRig()
        let capturer = rig.capturer(for: SCContentFilter())
        try await capturer.start()
        let whileSharing = rig.picker.isActive
        var whilePicking = false
        rig.picker.onPresent = {
            whilePicking = rig.picker.isActive
            rig.screenPicker.end(.cancelled)
        }

        // Act
        let answer = await rig.screenPicker.pick()
        let afterCancel = rig.picker.isActive
        await capturer.stop()
        let afterStop = rig.picker.isActive

        // Assert
        #expect(whileSharing && whilePicking)
        #expect(answer == .cancelled)
        #expect(afterCancel)
        #expect(!afterStop)
    }

    /// A chosen content whose share never starts (the capture fails, the call refuses it) leaves the picker inactive;
    /// one whose share starts keeps it active until it stops.
    @Test func pickWhoseShareNeverStartsLeavesThePickerInactive() async throws {
        // Arrange
        let rig = SharingRig()
        let filter = SCContentFilter()
        var whilePicking = false
        rig.picker.onPresent = {
            whilePicking = rig.picker.isActive
            rig.screenPicker.chose(filter, for: nil)
        }

        // Act
        let picked = await rig.screenPicker.pick()
        let afterFailedShare = rig.picker.isActive
        _ = await rig.screenPicker.pick()
        let capturer = rig.capturer(for: filter)
        try await capturer.start()
        let afterShare = rig.picker.isActive
        await capturer.stop()

        // Assert
        #expect(whilePicking)
        #expect(picked == .picked(ScreenShareSelection(contentID: "picked-1")))
        #expect(!afterFailedShare)
        #expect(afterShare)
        #expect(rig.registered.count == 2)
    }

    /// Content the user chose from the menu bar item for the running stream reaches that capture: its filter, the
    /// stream's filter and the stream's size follow the new content, and a restart starts from it; nothing is
    /// registered with the engine.
    @Test func menuBarContentChangeReachesTheRunningCaptureAtItsSize() async throws {
        // Arrange
        let rig = SharingRig()
        let window = SCContentFilter()
        let display = SCContentFilter()
        rig.geometry[ObjectIdentifier(window)] = ScreenContentGeometry(rect: CGRect(x: 0, y: 0, width: 800, height: 600), scale: 2)
        rig.geometry[ObjectIdentifier(display)] = ScreenContentGeometry(rect: CGRect(x: 0, y: 0, width: 1512, height: 982), scale: 2)
        let capturer = rig.capturer(for: window)
        try await capturer.start()
        let stream = try #require(rig.streams.last)

        // Act
        rig.screenPicker.chose(display, for: stream.identity)
        let size = capturer.pixelSize
        let followed = capturer.filter === display
        try await capturer.share(capturer.filter)
        let restarted = rig.streams.last?.started
        await capturer.stop()

        // Assert
        #expect(followed)
        #expect(stream.updates.map { ObjectIdentifier($0.filter) } == [ObjectIdentifier(display)])
        #expect(stream.updates.map { CGSize(width: $0.configuration.width, height: $0.configuration.height) } == [CGSize(width: 3024, height: 1964)])
        #expect(size == CGSize(width: 3024, height: 1964))
        #expect(restarted == ObjectIdentifier(display))
        #expect(rig.registered.isEmpty)
    }

    /// A choice that arrives while no pick waits and no running stream is named is dropped: nothing is registered and
    /// no capture changes.
    @Test func choiceWithNoPickAndNoStreamIsDropped() async throws {
        // Arrange
        let rig = SharingRig()
        let capturer = rig.capturer(for: SCContentFilter())
        try await capturer.start()
        let first = capturer.filter

        // Act
        rig.screenPicker.chose(SCContentFilter(), for: nil)
        rig.screenPicker.chose(SCContentFilter(), for: ObjectIdentifier(rig.picker))
        let kept = capturer.filter === first
        await capturer.stop()

        // Assert
        #expect(rig.registered.isEmpty)
        #expect(kept)
        #expect(rig.streams.last?.updates.isEmpty == true)
    }
}

/// A picker, its activity, a screen picker registering into a list, and captures over recording streams.
@MainActor
private final class SharingRig {
    /// The recording system picker.
    let picker = RecordingContentPicker()
    /// The activity over it.
    let sharing: ScreenSharingActivity
    /// The screen picker under test.
    let screenPicker: SystemScreenPicker
    /// The content registered, in order.
    var registered: [SCContentFilter] {
        registry.filters
    }
    /// Where the screen picker registers.
    private let registry = ContentRegistry()
    /// The streams made, in order.
    private(set) var streams: [RecordingCaptureStream] = []
    /// The geometry of each filter by identity; a filter not listed is 640 x 480 points at 1x.
    var geometry: [ObjectIdentifier: ScreenContentGeometry] = [:]
    /// The factory the video sources come from: a test engine's, over the silent audio device.
    private let factory = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource).ensureFactory()

    /// A rig with nothing picked.
    init() {
        sharing = ScreenSharingActivity(picker: picker)
        let registry = registry
        screenPicker = SystemScreenPicker(sharing: sharing) { filter in
            registry.filters.append(filter)
            return ScreenShareSelection(contentID: "picked-\(registry.filters.count)")
        }
    }

    /// A capture of `filter` over a recording stream.
    func capturer(for filter: SCContentFilter) -> ScreenShareCapturer {
        ScreenShareCapturer(
            filter: filter, source: factory.videoSource(forScreenCast: true), sharing: sharing, report: { _ in },
            makeStream: { [unowned self] filter, _, _ in
                let stream = RecordingCaptureStream(filter: filter)
                streams.append(stream)
                return stream
            },
            geometry: { [unowned self] filter in
                geometry[ObjectIdentifier(filter)] ?? ScreenContentGeometry(rect: CGRect(x: 0, y: 0, width: 640, height: 480), scale: 1)
            })
    }
}

/// The content a screen picker registered.
@MainActor
private final class ContentRegistry {
    /// The filters, in order.
    var filters: [SCContentFilter] = []
}

/// The system picker as the tests see it: its activity, and what the user does when it shows.
@MainActor
private final class RecordingContentPicker: ContentSharingPicking {
    /// Whether it is active.
    var isActive = false
    /// What the user does when the picker shows: chooses, cancels or nothing.
    var onPresent: () -> Void = {}

    /// Observers are not called back; the tests call the screen picker directly.
    func add(_ observer: any SCContentSharingPickerObserver) {}

    /// The user acts.
    func present() {
        onPresent()
    }
}

/// A screen stream that records what it was asked.
@MainActor
private final class RecordingCaptureStream: ScreenCaptureStream {
    /// The filter it was made with.
    let filter: SCContentFilter
    /// The identity of the filter it started capturing.
    private(set) var started: ObjectIdentifier?
    /// The updates asked for, in order.
    private(set) var updates: [(filter: SCContentFilter, configuration: SCStreamConfiguration)] = []

    /// A stream of `filter`.
    init(filter: SCContentFilter) {
        self.filter = filter
    }

    /// The stream's identity.
    var identity: ObjectIdentifier {
        ObjectIdentifier(self)
    }

    /// Records the start.
    func startCapture() async throws {
        started = ObjectIdentifier(filter)
    }

    /// Nothing to stop.
    func stopCapture() async throws {}

    /// Records the update.
    func update(_ filter: SCContentFilter, configuration: SCStreamConfiguration) {
        updates.append((filter, configuration))
    }
}
