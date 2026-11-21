import AppKit
import FabricComponents
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricSync
import FabricUI
import Foundation

/// The message actions a user takes on a row, driven as VoiceOver takes them (PLAN W15.2; DESIGN.md 3.8.5: every action
/// is reachable four ways, the row's custom actions among them): the row view the timeline draws for the event offers
/// its actions under their names, gated as the menu and the hover bar gate them, and the test performs the one it names.
/// An action the row does not offer fails the test there, as a user would find no such item.
///
/// ```swift
/// try await app.perform(.edit, on: sent)
/// try await app.saveEdit("Lunch at one?")
/// ```
extension CapabilityApp {
    /// The conversation's row of `event`, as the window draws it now; nil while it shows none.
    func shownItem(_ event: EventId) throws -> TimelineItem? {
        try TimelineItem.row(.item(.event(event)), in: window.timeline.displayed)
    }

    /// The thread card's row of `event`, as the card draws it now; nil while the card shows none.
    func shownThreadItem(_ event: EventId) throws -> TimelineItem? {
        try TimelineItem.row(.item(.event(event)), in: window.threadCard.timeline.displayed)
    }

    /// The thread card's message rows, in order, as `shownMessages()` reads the conversation's.
    func shownThreadMessages() throws -> [ShownMessage] {
        try window.threadCard.timeline.displayed.compactMap(ShownMessage.init(item:))
    }

    /// The names of the actions the row of `event` in `place` offers now, as VoiceOver lists them; none while the row
    /// is not drawn.
    func offeredActions(on event: EventId, in place: ShownTimeline = .conversation) -> [String] {
        ((try? rowView(of: event, in: place))?.accessibilityCustomActions() ?? []).map(\.name)
    }

    /// Performs `action` on the row of `event` in `place` through the row's custom action of that name, the action the
    /// row's menu, hover bar and VoiceOver offer alike.
    func perform(_ action: TimelineRowAction, on event: EventId, in place: ShownTimeline = .conversation) async throws {
        let offered = try rowView(of: event, in: place).accessibilityCustomActions() ?? []
        guard let custom = offered.first(where: { $0.name == action.title }), let handler = custom.handler else {
            throw MessageActionFailure.notOffered(action.title, offered: offered.map(\.name))
        }
        await act { _ = handler() }
    }

    /// The names of the hover bar's cells (C51) on the row of `event` in the conversation, as VoiceOver reads them: the
    /// pointer enters the row and the bar shows its cells; a disabled cell is listed in `disabled`.
    func hoverCells(on event: EventId) async throws -> (names: [String], disabled: [String]) {
        let row = try rowView(of: event, in: .conversation)
        let timeline = try window.timeline
        await act { timeline.hoverChanged(row, hovering: true) }
        let buttons = timeline.hoverBar.cellButtons
        let names = buttons.map { $0.accessibilityLabel() ?? "" }
        return (names, buttons.filter { !$0.isEnabled }.map { $0.accessibilityLabel() ?? "" })
    }

    /// Points at the row of `event` in the conversation and clicks the hover bar's cell `name`, as a user does; a cell
    /// the bar does not show, or shows disabled, fails the test there.
    func pressHoverCell(_ name: String, on event: EventId) async throws {
        let shown = try await hoverCells(on: event)
        guard let button = try window.timeline.hoverBar.cellButtons.first(where: { $0.accessibilityLabel() == name }), button.isEnabled else {
            throw MessageActionFailure.notOffered(name, offered: shown.names.filter { !shown.disabled.contains($0) })
        }
        await act { button.performClick(nil) }
    }

    /// The conversation's loaded row views by their rows' names, each with its view's identity and how many times it was
    /// configured: what a test compares across an update to tell a row kept from a row made again.
    func loadedRowViews() throws -> [TimelineRowID: LoadedRowView] {
        let timeline = try window.timeline
        var views: [TimelineRowID: LoadedRowView] = [:]
        timeline.table.enumerateAvailableRowViews { view, _ in
            guard let row = view as? TimelineRowView, let id = row.item?.id else {
                return
            }
            views[id] = LoadedRowView(view: ObjectIdentifier(row), configurations: row.configurationCount)
        }
        return views
    }

    /// The row view the table draws for `event` in `place`.
    func rowView(of event: EventId, in place: ShownTimeline) throws -> TimelineRowView {
        let timeline = try place == .conversation ? window.timeline : window.threadCard.timeline
        guard let row = TimelineItem.index(ofRow: .item(.event(event)), in: timeline.displayed) else {
            throw MessageActionFailure.noRow(event)
        }
        guard let view = timeline.table.rowView(atRow: row, makeIfNecessary: true) as? TimelineRowView else {
            throw MessageActionFailure.noRowView(event)
        }
        return view
    }

    /// Replaces the text of the message edited in place with `text` and presses Return, as Save Changes does.
    func saveEdit(_ text: String) async throws {
        guard let editor = try window.pane.inlineEditor else {
            throw MessageActionFailure.noEditor
        }
        await act {
            editor.composer.textView.setDocument(Self.document(text))
            editor.save()
        }
    }

    /// Types `text` into the thread card's composer one key at a time and presses Return through its text view, as
    /// `send(_:)` does in the conversation's.
    func sendInThread(_ text: String) async throws {
        guard let composer = try window.threadCard.composer else {
            throw MessageActionFailure.noThreadComposer
        }
        await type(text, into: composer)
        await pressReturn(in: composer)
    }

    /// One paragraph of plain `text`, as typing it leaves the box.
    static func document(_ text: String) -> RichDocument {
        RichDocument(blocks: [.paragraph([.text(UserText(text))])])
    }
}

/// Which of the window's timelines an action is taken in.
enum ShownTimeline: Equatable {
    /// The conversation's.
    case conversation
    /// The thread card's.
    case threadCard
}

extension ShownMessage {
    /// A message row's event, sender and visible text; nil for any other row.
    init?(item: TimelineItem) {
        guard case .message(let message) = item.content else {
            return nil
        }
        self.init(event: message.header.event, sender: message.header.sender, text: VisibleText.of(message.document))
    }
}

/// Why a message action could not be taken.
enum MessageActionFailure: Error, CustomStringConvertible {
    /// The timeline draws no row of the event.
    case noRow(EventId)
    /// The table gave no row view for the event's row.
    case noRowView(EventId)
    /// The row does not offer the action; the actions it offers.
    case notOffered(String, offered: [String])
    /// No message is edited in place.
    case noEditor
    /// The thread card shows no composer.
    case noThreadComposer

    /// What went wrong.
    var description: String {
        switch self {
        case .noRow(let event): "the timeline draws no row of \(event.rawValue)"
        case .noRowView(let event): "the table gave no row view for \(event.rawValue)"
        case .notOffered(let action, let offered): "the row does not offer \(action); it offers \(offered)"
        case .noEditor: "no message is edited in place"
        case .noThreadComposer: "the thread card shows no composer"
        }
    }
}

/// A loaded row view as `CapabilityApp.loadedRowViews()` reads it.
struct LoadedRowView: Equatable {
    /// The view's identity.
    let view: ObjectIdentifier
    /// How many times it was configured.
    let configurations: Int
}
