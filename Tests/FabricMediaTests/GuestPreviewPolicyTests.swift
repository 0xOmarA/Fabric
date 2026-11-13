import FabricAPI
import FabricMedia
import Testing

/// A guest's link previews (EI 1.36, ES 1.4.7, 1.5.8): `preview_url` is not on `guest_access.md`'s list.
struct GuestPreviewPolicyTests {
    /// Generated over every room encryption, pair of settings, room setting and link list: a guest's token always gives
    /// `.skip(.guestAccount)` and no `PreviewPermit`, and every member decision is the decision of the policy's table
    /// (re-derived here).
    @Test(arguments: PreviewRoomEncryption.allCases, LinkPreviewSetting.allCases)
    func previewPolicyNeverPreviewsForAGuest(_ room: PreviewRoomEncryption, _ setting: LinkPreviewSetting) {
        // Arrange
        let lists: [[MessageLink]] = [
            [], [MessageLink(text: "https://example.com/a", placement: .prose)], [MessageLink(text: "https://example.com/a", placement: .code)],
            [MessageLink(text: "mailto:a@example.com", placement: .prose)],
        ]
        let roomSettings: [RoomPreviewSetting] = [.allowed, .turnedOff]

        // Act
        var guest: [PreviewDecision] = []
        var member: [PreviewDecision] = []
        var expectedMember: [PreviewDecision] = []
        for encrypted in LinkPreviewSetting.allCases {
            let settings = LinkPreviewSettings(shown: setting, inEncryptedRooms: encrypted)
            for roomSetting in roomSettings {
                for links in lists {
                    guest.append(PreviewPolicy.decide(room: room, settings: settings, roomSetting: roomSetting, access: .guest, links: links))
                    member.append(PreviewPolicy.decide(room: room, settings: settings, roomSetting: roomSetting, access: .member, links: links))
                    expectedMember.append(Self.memberDecision(room: room, settings: settings, roomSetting: roomSetting, links: links))
                }
            }
        }

        // Assert
        #expect(guest.allSatisfy { $0 == .skip(.guestAccount) })
        #expect(member == expectedMember)
    }

    /// The member's table of ES 1.5.8, as the oracle.
    private static func memberDecision(
        room: PreviewRoomEncryption, settings: LinkPreviewSettings, roomSetting: RoomPreviewSetting, links: [MessageLink]
    ) -> PreviewDecision {
        switch (room, settings.shown, settings.inEncryptedRooms, roomSetting) {
        case (.unknown, _, _, _): return .skip(.roomEncryptionUnknown)
        case (.encrypted, .off, _, _), (.encrypted, .on, .off, _): return .skip(.roomEncrypted)
        case (.unencrypted, .off, _, _): return .skip(.settingOff)
        case (_, .on, _, .turnedOff): return .skip(.roomTurnedOff)
        case (_, .on, _, .allowed):
            guard let first = links.first(where: { $0.placement == .prose }) else {
                return .skip(.noLink)
            }
            guard first.text.hasPrefix("https://") else {
                return .skip(.notHTTP)
            }
            return PreviewPolicy.decide(room: room, settings: settings, roomSetting: roomSetting, access: .member, links: links)
        }
    }
}
