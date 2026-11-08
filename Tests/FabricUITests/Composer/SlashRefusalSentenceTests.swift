import FabricCore
import FabricPresentation
import FabricUI
import Testing

/// The sentence of each refused room command (DESIGN 3.11's notice rows, CR-W14-22 (8), CR-W12-73): the composer's
/// notice and the window's sheet say the same sentence, so each command and reason has its own, and a target the user
/// does not outrank is named in it, isolated for bidirectional text.
@Suite
struct SlashRefusalSentenceTests {
    /// The target of the refusals.
    static let ava = try! UserId("@ava:example.org")

    /// A command refused for the user's power says that command's lack-of-power sentence, and one whose target's role is
    /// the same as the user's or higher names the target in that command's own role sentence: `/kick` "remove", `/ban`
    /// "ban", `/unban` "unban". The composer's notice reads the same sentence.
    @Test func eachRefusedCommandSaysItsOwnSentenceAndNamesATargetItDoesNotOutrank() {
        // Arrange
        let named = SlashRefusalReason.targetNotOutranked(Self.ava, shownAs: UserText("Ava Chen"))
        let refusals = [
            SlashRefusal(command: .invite, reason: .lacksPower), SlashRefusal(command: .kick, reason: .lacksPower),
            SlashRefusal(command: .kick, reason: named), SlashRefusal(command: .ban, reason: .lacksPower), SlashRefusal(command: .ban, reason: named),
            SlashRefusal(command: .unban, reason: .lacksPower), SlashRefusal(command: .unban, reason: named),
            SlashRefusal(command: .topic, reason: .lacksPower),
        ]

        // Act
        let sentences = refusals.map(\.sentence)
        let notice = ComposerNotice.commandRefused(SlashRefusal(command: .ban, reason: named)).text

        // Assert
        #expect(
            sentences == [
                "You can't invite people to this conversation.",
                "You can't remove people from this conversation.",
                "\u{2068}Ava Chen\u{2069}'s role is the same as yours or higher, so you can't remove them.",
                "You can't ban people from this conversation.",
                "\u{2068}Ava Chen\u{2069}'s role is the same as yours or higher, so you can't ban them.",
                "You can't unban people in this conversation.",
                "\u{2068}Ava Chen\u{2069}'s role is the same as yours or higher, so you can't unban them.",
                "You can't change the topic of this conversation.",
            ])
        #expect(notice == "\u{2068}Ava Chen\u{2069}'s role is the same as yours or higher, so you can't ban them.")
    }
}
