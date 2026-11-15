import AppKit
import FabricPlatform
import Foundation
import Testing

/// The driver's `quit-event`: a test copy sends its own process the quit Apple event an outside quit sends, with
/// loginwindow's log-out reason when asked, after the answer, and with the send option that forbids a consent
/// question, so delivering a quit to a test copy can never put an Automation prompt on the screen. The tests build the
/// event and the answer and never send one (that would quit the test host).
@MainActor
struct SuiteQuitEventTests {
    /// The event is 'aevt'/'quit' to the given process; a log out carries `kAEReallyLogOut` as its reason, a plain quit
    /// none; it is sent without awaiting a reply and never asks for consent.
    @Test func eventIsTheQuitAnOutsideQuitSendsAndNeverAsks() {
        // Arrange
        let quit = SuiteQuitEvent(pid: 4321, reason: .quit)
        let logout = SuiteQuitEvent(pid: 4321, reason: .logout)

        // Act
        let events = [quit.event, logout.event]

        // Assert
        #expect(events.allSatisfy { $0.eventClass == AEEventClass(kCoreEventClass) && $0.eventID == AEEventID(kAEQuitApplication) })
        let target = NSAppleEventDescriptor(processIdentifier: 4321)
        #expect(events.allSatisfy { ($0.attributeDescriptor(forKeyword: AEKeyword(keyAddressAttr))?.data).map { $0 == target.data } == true })
        #expect(events[0].attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) == nil)
        #expect(events[1].attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.typeCodeValue == OSType(kAEReallyLogOut))
        #expect(SuiteQuitEvent.options.contains(.noReply))
        #expect(SuiteQuitEvent.options.rawValue & 0x0002_0000 == 0x0002_0000)
    }

    /// The command answers before it sends (the send follows the answer), names the reason, and refuses any argument
    /// but `logout` without sending anything.
    @Test func commandAnswersThenSendsAndRefusesOtherArguments() {
        // Arrange
        let pid = getpid()
        let asked = [["quit-event", "\(pid)"], ["quit-event", "\(pid)", "logout"], ["quit-event", "\(pid)", "restart"]]

        // Act
        let outcomes = asked.map { SuiteDriverCommands.answer($0, pid: pid) { NSApplication.shared } }

        // Assert
        #expect(outcomes.map(\.answer.out) == ["sending quit\n", "sending logout\n", ""])
        #expect(outcomes.map(\.answer.status) == [0, 0, 64])
        #expect(outcomes.map { $0.then != nil } == [true, true, false])
    }
}
