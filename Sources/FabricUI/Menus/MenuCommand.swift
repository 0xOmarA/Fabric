/// A Fabric command of the main menu (ES 1.8.8): every command that is not one of the text system's or the
/// application's standard actions.
///
/// All of them share one action, `performFabricCommand(_:)`, and carry the command in their menu item, so one
/// responder (`MenuCommandResponder`) validates and performs every one of them, and a command can never be reachable
/// through a selector the app forgot to implement.
nonisolated package enum MenuCommand: Sendable, Hashable {
    /// Fabric › Settings.
    case settings
    /// File › New Message.
    case newMessage
    /// File › New Room.
    case newRoom
    /// File › Join Room.
    case joinRoom
    /// Edit › Search All Rooms.
    case searchAllRooms
    /// View › Toggle Sidebar.
    case toggleSidebar
    /// View › Toggle Inspector.
    case toggleInspector
    /// View › Threads.
    case threads
    /// View › Members.
    case members
    /// View › Bigger.
    case bigger
    /// View › Smaller.
    case smaller
    /// View › Actual Size.
    case actualSize
    /// Go › Quick Switcher.
    case quickSwitcher
    /// Go › Back.
    case back
    /// Go › Forward.
    case forward
    /// Go › Previous Room.
    case previousRoom
    /// Go › Next Room.
    case nextRoom
    /// Go › Previous Unread.
    case previousUnread
    /// Go › Next Unread.
    case nextUnread
    /// Go › Jump to Latest.
    case jumpToLatest
    /// Go › Jump to First Unread.
    case jumpToFirstUnread
    /// Go › Space 1 to 9.
    case space(SpaceSlot)
    /// Room › Reply.
    case reply
    /// Room › Reply in Thread.
    case replyInThread
    /// Room › React.
    case react
    /// Room › Mark as Read.
    case markAsRead
    /// Room › Room Info.
    case roomInfo
    /// Room › Start Voice Call.
    case startVoiceCall
    /// Room › Start Video Call.
    case startVideoCall
    /// Room › Leave.
    case leaveRoom
    /// Window › Main Window.
    case showMainWindow
    /// Window › Call Window.
    case showCallWindow
    /// Help › Fabric Help.
    case help
    /// Help › Export Logs.
    case exportLogs
    /// Help › Report a Problem.
    case reportProblem
}

/// One of the first nine spaces of the rail, reached with ⌘1 to ⌘9.
nonisolated package enum SpaceSlot: Int, Sendable, Hashable, CaseIterable {
    /// ⌘1.
    case one = 1
    /// ⌘2.
    case two
    /// ⌘3.
    case three
    /// ⌘4.
    case four
    /// ⌘5.
    case five
    /// ⌘6.
    case six
    /// ⌘7.
    case seven
    /// ⌘8.
    case eight
    /// ⌘9.
    case nine
}

/// Who carries out Fabric's menu commands: the window's controller, installed by the composition root.
package protocol MenuCommandHandling: AnyObject {
    /// Whether `command` applies now (a room is open, a message is selected, a call exists).
    func canPerform(_ command: MenuCommand) -> Bool
    /// Carries out `command`.
    func perform(_ command: MenuCommand)
}
