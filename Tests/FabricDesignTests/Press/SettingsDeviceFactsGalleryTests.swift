import AppKit
import FabricPresentation
import FabricUI
import Testing

/// Settings renders each capture permission and its destination independently of cache state.
@MainActor
@Suite(.serialized)
struct SettingsDeviceFactsGalleryTests {
    /// The warning leads to the Permissions group, which has one labelled control for each denied permission.
    @Test func deniedCapturePermissionsOpenTheirOwnDestinations() {
        // Arrange
        DrawnTextReader.enable()
        var opened: [CapturePrivacyPane] = []
        let model = SettingsLocalModel(
            values: .standard,
            actions: SettingsLocalActions(write: { _, _ in }, clearMediaCache: {}, openPrivacySettings: { opened.append($0) }))
        model.show(SettingsMachineFacts(cameras: [], camera: .notAllowed, microphone: .notAllowed, mediaCache: .measuring))
        let calls = SettingsPressWindow(account: StoragePanePressTests.ava, pane: .calls) { _ in SettingsPaneViews.calls(model) }
        defer { calls.close() }

        // Act
        let showsWarning = calls.shows(LocalPaneCopy.microphoneBanner)
        let showsOldAction = calls.shows("Open Privacy Settings…")
        let cameraOpened = calls.press("Camera Privacy…")
        let microphoneOpened = calls.press("Microphone Privacy…")

        // Assert
        #expect(showsWarning)
        #expect(!showsOldAction)
        #expect(cameraOpened && microphoneOpened)
        #expect(opened == [.camera, .microphone])
    }

    /// Mistake: Clear Media Cache… offered at 0 bytes (C-275): an empty cache says it uses 0 bytes and offers nothing to
    /// clear; one that holds bytes keeps the button.
    @Test func anEmptyMediaCacheOffersNothingToClear() throws {
        // Arrange
        DrawnTextReader.enable()
        let account = StoragePanePressTests.ava
        let empty = SettingsLocalModel(values: .standard, actions: .inert)
        empty.show(SettingsMachineFacts(cameras: [], camera: .allowed, microphone: .allowed, mediaCache: .measured(0)))
        let full = SettingsLocalModel(values: .standard, actions: .inert)
        full.show(SettingsMachineFacts(cameras: [], camera: .allowed, microphone: .allowed, mediaCache: .measured(2_048)))

        // Act
        let emptyWindow = SettingsPressWindow(account: account, pane: .messagesAndMedia) { settings in
            SettingsPaneViews.messagesAndMedia(empty, activity: .notOffered, settings: settings)
        }
        let emptyLabels = emptyWindow.labels()
        emptyWindow.close()
        let fullWindow = SettingsPressWindow(account: account, pane: .messagesAndMedia) { settings in
            SettingsPaneViews.messagesAndMedia(full, activity: .notOffered, settings: settings)
        }
        let fullLabels = fullWindow.labels()
        fullWindow.close()

        // Assert
        #expect(emptyLabels.contains { $0.contains(LocalPaneCopy.mediaCache(.measured(0))) }, "\(emptyLabels)")
        #expect(!emptyLabels.contains(LocalPaneCopy.clearMediaCache), "\(emptyLabels)")
        #expect(fullLabels.contains(LocalPaneCopy.clearMediaCache), "\(fullLabels)")
    }

    /// A completed cache read leaves the settled capture permission rows and privacy button alone.
    @Test(arguments: DesignAppearance.allCases)
    func cacheCompletionPreservesTheCurrentCameraAndMicrophoneRows(appearance: DesignAppearance) {
        // Arrange
        DrawnTextReader.enable()
        let model = SettingsLocalModel(values: .standard, actions: SettingsLocalActions(write: { _, _ in }, clearMediaCache: {}, openPrivacySettings: { _ in }))
        let shown = SettingsMachineFacts(cameras: [], camera: .allowed, microphone: .notAllowed, mediaCache: .measuring)
        model.show(shown)
        let calls = SettingsPressWindow(account: StoragePanePressTests.ava, pane: .calls) { _ in SettingsPaneViews.calls(model) }
        calls.window.appearance = appearance.appearance
        calls.layout()
        let before = calls.labels()

        // Act
        model.showMediaCache(.measured(2048))
        calls.layout()
        let after = calls.labels()
        calls.close()

        // Assert
        #expect(before.contains(LocalPaneCopy.permission(.camera, .allowed)), "\(before)")
        #expect(before.contains(LocalPaneCopy.permission(.microphone, .notAllowed)), "\(before)")
        #expect(after == before, "\(after)")
        #expect(model.facts.mediaCache == .measured(2048))
    }
}
