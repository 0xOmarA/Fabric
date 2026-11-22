import AppKit
import FabricPresentation
import FabricUI
import Testing

/// Calls and Messages & media render independent facts after a media cache completion.
@MainActor
@Suite(.serialized)
struct SettingsDeviceFactsGalleryTests {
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
