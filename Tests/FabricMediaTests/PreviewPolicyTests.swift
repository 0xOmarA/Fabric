import FabricAPI
import FabricMedia
import Testing

/// The URL preview decision (ES 1.5.8, MEDIA-08).
struct PreviewPolicyTests {
    /// A room whose encryption is not known never requests a preview, whatever the settings say: it may be encrypted.
    @Test(arguments: LinkPreviewSetting.allCases, LinkPreviewSetting.allCases)
    func roomOfUnknownEncryptionNeverRequestsPreview(_ shown: LinkPreviewSetting, _ encrypted: LinkPreviewSetting) {
        // Arrange
        let links = [MessageLink(text: "https://example.com/a", placement: .prose)]

        // Act
        let decision = PreviewPolicy.decide(
            room: .unknown, settings: LinkPreviewSettings(shown: shown, inEncryptedRooms: encrypted), roomSetting: .allowed, access: .member,
            links: links)

        // Assert
        #expect(decision == .skip(.roomEncryptionUnknown))
    }

    /// An encrypted room requests previews only when the person turned on both "Show link previews" and "Also in
    /// encrypted conversations"; the defaults request nothing there.
    @Test func encryptedRoomRequestsOnlyWhenBothSettingsAreOn() {
        // Arrange
        let links = [MessageLink(text: "https://example.com/a", placement: .prose)]
        let decide = { (settings: LinkPreviewSettings) in
            PreviewPolicy.decide(room: .encrypted, settings: settings, roomSetting: .allowed, access: .member, links: links)
        }

        // Act
        let standard = decide(.standard)
        let encryptedOnly = decide(LinkPreviewSettings(shown: .off, inEncryptedRooms: .on))
        let both = decide(LinkPreviewSettings(shown: .on, inEncryptedRooms: .on))

        // Assert
        #expect(standard == .skip(.roomEncrypted))
        #expect(encryptedOnly == .skip(.roomEncrypted))
        #expect(Self.urls(both) == ["https://example.com/a"])
    }

    /// An unencrypted room with the defaults requests up to three distinct links outside code, in the order the message
    /// shows them: a repeated link is asked for once and the fourth distinct link is left out.
    @Test func unencryptedRoomRequestsUpToThreeDistinctLinksOutsideCode() {
        // Arrange
        let links = [
            MessageLink(text: "https://inside.example/code", placement: .code),
            MessageLink(text: "https://first.example/page", placement: .prose),
            MessageLink(text: "mailto:a@example.com", placement: .prose),
            MessageLink(text: "https://first.example/page", placement: .prose),
            MessageLink(text: "https://second.example/page", placement: .prose),
            MessageLink(text: "http://third.example/", placement: .prose),
            MessageLink(text: "https://fourth.example/", placement: .prose),
        ]

        // Act
        let decision = PreviewPolicy.decide(room: .unencrypted, settings: .standard, roomSetting: .allowed, access: .member, links: links)

        // Assert
        #expect(Self.urls(decision) == ["https://first.example/page", "https://second.example/page", "http://third.example/"])
        #expect(PreviewPolicy.mostCards == 3)
    }

    /// "Show link previews" off, the room's own switch, links only inside code and non-HTTP links each prevent a
    /// request in an unencrypted room.
    @Test func settingsAndLinkKindsPreventRequestsInUnencryptedRoom() {
        // Arrange
        let prose = [MessageLink(text: "https://example.com", placement: .prose)]
        let codeOnly = [MessageLink(text: "https://example.com", placement: .code)]
        let mail = [MessageLink(text: "mailto:a@example.com", placement: .prose)]
        let off = LinkPreviewSettings(shown: .off, inEncryptedRooms: .on)

        // Act
        let settingOff = PreviewPolicy.decide(room: .unencrypted, settings: off, roomSetting: .allowed, access: .member, links: prose)
        let roomOff = PreviewPolicy.decide(room: .unencrypted, settings: .standard, roomSetting: .turnedOff, access: .member, links: prose)
        let inCode = PreviewPolicy.decide(room: .unencrypted, settings: .standard, roomSetting: .allowed, access: .member, links: codeOnly)
        let notHTTP = PreviewPolicy.decide(room: .unencrypted, settings: .standard, roomSetting: .allowed, access: .member, links: mail)

        // Assert
        #expect(settingOff == .skip(.settingOff))
        #expect(roomOff == .skip(.roomTurnedOff))
        #expect(inCode == .skip(.noLink))
        #expect(notHTTP == .skip(.notHTTP))
    }

    /// The URLs a decision permits, empty for a skip.
    static func urls(_ decision: PreviewDecision) -> [String] {
        guard case .request(let permits) = decision else {
            return []
        }
        return permits.all.map(\.url.text)
    }
}
