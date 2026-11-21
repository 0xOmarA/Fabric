import AppKit
import FabricCore
import FabricUI
import FabricVoIP
import Testing

/// The one rule of a ringing call's buttons (DESIGN.md 3.25.3, 3.29.6), and the ring mirror drawing what it offers.
@MainActor
struct RingResponseTests {
    /// Every combination of the answering fact, the account's sending and its connection: an account that cannot send is
    /// offered neither button; a room that refuses the answer drops Join; offline Join is disabled with its reason; Not
    /// Now is offered whenever the account can send.
    @Test func ringOffersWhatTheServerCanHonour() {
        // Arrange
        let answerings: [Bool?] = [true, nil, false]
        let standings = [AccountSending.maySend, .cannotSend].flatMap { sending in
            [RingConnection.online, .offline].map { RingStanding(sending: sending, connection: $0) }
        }

        // Act
        let responses = answerings.flatMap { answering in standings.map { RingResponse(answering: answering, standing: $0) } }

        // Assert
        let enabled = RingResponse(answering: true, standing: .ready)
        #expect(enabled.answer == .enabled && enabled.decline == .enabled)
        #expect(responses.map(\.answer) == [
            .enabled, .disabled(.offline), .absent, .absent,
            .pending, .pending, .absent, .absent,
            .absent, .absent, .absent, .absent,
        ])
        #expect(responses.map(\.decline) == [
            .enabled, .enabled, .absent, .absent,
            .enabled, .enabled, .absent, .absent,
            .enabled, .enabled, .absent, .absent,
        ])
        #expect(responses.map(\.offersNothing) == [false, false, true, true, false, false, true, true, false, false, true, true])
    }

    /// The mirror draws the rule's buttons: both enabled; offline Join drawn disabled with the offline reason as its help
    /// while Not Now acts; Not Now alone where the room refuses the answer.
    @Test func mirrorDrawsTheRulesButtons() {
        // Arrange
        let video = CallFacts.test(.incoming, media: .video, session: nil)
        let face = AvatarContent.person("@ava:example.org")
        let offline = RingStanding(sending: .maySend, connection: .offline)
        let responses = [
            RingResponse(answering: true, standing: .ready), RingResponse(answering: true, standing: offline),
            RingResponse(answering: false, standing: .ready), RingResponse(answering: nil, standing: .ready),
        ]

        // Act
        let mirrors = responses.map { response in
            RingMirrorPanel(content: RingMirrorContent(video, response: response), name: UserText("Ava"), face: face) { _ in }.row
        }
        let drawn = mirrors.map { mirror in
            [CallControl.answer, .decline].map { control in mirror.button(for: control).map { $0.isEnabled } }
        }
        let offlineHelp = mirrors.dropFirst().first?.button(for: .answer)?.accessibilityHelp()

        // Assert
        #expect(drawn == [[true, true], [false, true], [nil, true], [nil, true]])
        #expect(offlineHelp == "You're offline, so the call can't be answered")
    }
}
