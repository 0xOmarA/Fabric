import FabricCore
import FabricPresentation
import FabricStore
import Foundation
import Testing

/// What makes a timeline read again: authenticity and the push highlight are computed at read time and
/// never stored (EI 1.23, DC 11.2), so a trust change marked at any user's scope and a change of the account's push rules
/// concern every open window, while another room's timeline traffic does not.
@Suite
struct TimelineInterestTests {
    /// The window's room.
    static let room = try! RoomId("!interest:example.org")
    /// Another room.
    static let elsewhere = try! RoomId("!elsewhere:example.org")
    /// A formatter.
    static let formatter = TimeFormatter(calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US_POSIX"))

    /// A device list or cross-signing change of one user (marked at that user's scope) concerns the timeline.
    @Test func trustChangeOfAnyUserTouchesTheTimeline() {
        // Arrange
        let definition = TimelineDefinition(own: PresentationStore.own)
        let parameters = TimelineParameters(room: Self.room, thread: .main, anchor: .liveEnd, rows: .page, formatter: Self.formatter)
        let changes = DirtySet([.trust: [.user(PresentationStore.alice)]])

        // Act
        let touched = definition.touches(changes, parameters: parameters)

        // Assert
        #expect(touched)
    }

    /// A change of the account's push rules concerns the timeline, whose rows carry the push highlight.
    @Test func pushRuleChangeTouchesTheTimeline() {
        // Arrange
        let definition = TimelineDefinition(own: PresentationStore.own)
        let parameters = TimelineParameters(room: Self.room, thread: .main, anchor: .liveEnd, rows: .page, formatter: Self.formatter)
        let changes = DirtySet([.pushRules: [.account]])

        // Act
        let touched = definition.touches(changes, parameters: parameters)

        // Assert
        #expect(touched)
    }

    /// Another room's timeline changes do not concern the window.
    @Test func otherRoomsTimelineDoesNotTouchTheTimeline() {
        // Arrange
        let definition = TimelineDefinition(own: PresentationStore.own)
        let parameters = TimelineParameters(room: Self.room, thread: .main, anchor: .liveEnd, rows: .page, formatter: Self.formatter)
        let changes = DirtySet([.timeline: [.room(Self.elsewhere)]])

        // Act
        let touched = definition.touches(changes, parameters: parameters)

        // Assert
        #expect(!touched)
    }
}
