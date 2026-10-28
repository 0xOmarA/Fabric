import FabricCore
import FabricPresentation
import FabricProtocol
import Testing

/// The one join-rule-to-action rule the directory and the preview pane share (`_index.md` "Join rules", "Knocking on
/// rooms", "Restricted rooms"; DESIGN 3.16): every rule gives its action, and the preview's action for a user who
/// holds no deciding membership is that same action.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DirectoryJoinActionTests {
    /// A room whose members a restricted rule lets in.
    private static let space = try! RoomId("!space:example.org")
    /// The previewed room.
    private static let room = try! RoomId("!room:example.org")

    /// Every join rule gives its action: no rule and `public` join, `knock` knocks, `restricted` joins through its
    /// allowed rooms, `knock_restricted` offers both, and `invite`, `private` and a rule Fabric does not know need an
    /// invitation.
    @Test func everyJoinRuleGivesItsAction() {
        // Arrange
        let allowed = [Self.space]
        let rules: [JoinRule?] = [nil, .public, .knock, .restricted, .knockRestricted, .invite, .private, .unknown("org.example.future")]

        // Act
        let actions = rules.map { DirectoryJoinAction(joinRule: $0, allowedRooms: allowed) }

        // Assert
        #expect(
            actions == [
                .join, .join, .knock, .joinRestricted(allowedRooms: allowed), .joinRestrictedOrKnock(allowedRooms: allowed), .needsInvitation,
                .needsInvitation, .needsInvitation,
            ])
    }

    /// The preview pane's action for a user without a deciding membership is the rule's action for every join rule,
    /// allowed rooms included, so the directory and the preview cannot drift apart.
    @Test func previewAgreesWithTheRuleForEveryJoinRule() {
        // Arrange
        let allowed = [Self.space]
        let rules: [JoinRule?] = [nil, .public, .knock, .restricted, .knockRestricted, .invite, .private, .unknown("org.example.future")]

        // Act
        let previews = rules.map { rule in
            UnjoinedRoomPreview(summary: PreviewSamples.summary(Self.room, worldReadable: false, joinRule: rule, allowed: allowed), content: .notPeekable).action
        }

        // Assert
        #expect(previews == rules.map { RoomPreviewAction(DirectoryJoinAction(joinRule: $0, allowedRooms: allowed)) })
        #expect(
            previews == [
                .join, .join, .knock, .joinRestricted(allowedRooms: allowed), .joinRestrictedOrKnock(allowedRooms: allowed), .needsInvitation,
                .needsInvitation, .needsInvitation,
            ])
    }
}
