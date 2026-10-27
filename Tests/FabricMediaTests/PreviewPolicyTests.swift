import FabricAPI
import FabricMedia
import Testing

/// The URL preview decision (ES 1.5.8, MEDIA-08).
struct PreviewPolicyTests {
    /// Encrypted rooms and rooms of unknown encryption never request a preview, whatever the settings say.
    @Test(arguments: [PreviewRoomEncryption.encrypted, .unknown], LinkPreviewSetting.allCases)
    func encryptedOrUnknownRoomNeverRequestsPreview(_ room: PreviewRoomEncryption, _ setting: LinkPreviewSetting) {
        // Arrange
        let links = [MessageLink(text: "https://example.com/a", placement: .prose)]

        // Act
        let decision = PreviewPolicy.decide(room: room, setting: setting, roomSetting: .allowed, access: .member, links: links)

        // Assert
        #expect(decision == .skip(room == .encrypted ? .roomEncrypted : .roomEncryptionUnknown))
    }

    /// An unencrypted room requests the first link outside code when both settings allow it.
    @Test func unencryptedRoomRequestsFirstLinkOutsideCode() throws {
        // Arrange
        let links = [
            MessageLink(text: "https://inside.example/code", placement: .code),
            MessageLink(text: "https://first.example/page", placement: .prose),
            MessageLink(text: "https://second.example/page", placement: .prose),
        ]

        // Act
        let decision = PreviewPolicy.decide(room: .unencrypted, setting: .on, roomSetting: .allowed, access: .member, links: links)

        // Assert
        guard case .request(let permit) = decision else {
            Issue.record("expected a request, got \(decision)")
            return
        }
        #expect(permit.url == (try PreviewURL("https://first.example/page")))
    }

    /// The global setting, the room's setting, links only inside code and non-HTTP links each prevent a
    /// request in an unencrypted room.
    @Test func settingsAndLinkKindsPreventRequestsInUnencryptedRoom() {
        // Arrange
        let prose = [MessageLink(text: "https://example.com", placement: .prose)]
        let codeOnly = [MessageLink(text: "https://example.com", placement: .code)]
        let mail = [MessageLink(text: "mailto:a@example.com", placement: .prose)]

        // Act
        let settingOff = PreviewPolicy.decide(room: .unencrypted, setting: .off, roomSetting: .allowed, access: .member, links: prose)
        let roomOff = PreviewPolicy.decide(room: .unencrypted, setting: .on, roomSetting: .turnedOff, access: .member, links: prose)
        let inCode = PreviewPolicy.decide(room: .unencrypted, setting: .on, roomSetting: .allowed, access: .member, links: codeOnly)
        let notHTTP = PreviewPolicy.decide(room: .unencrypted, setting: .on, roomSetting: .allowed, access: .member, links: mail)

        // Assert
        #expect(settingOff == .skip(.settingOff))
        #expect(roomOff == .skip(.roomTurnedOff))
        #expect(inCode == .skip(.noLink))
        #expect(notHTTP == .skip(.notHTTP))
    }
}
