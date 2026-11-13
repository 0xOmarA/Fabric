package import AppKit
internal import FabricCore
package import FabricPresentation
internal import FabricStore
internal import FabricStrings
internal import SwiftUI

/// A room's member list in the inspector (ES 1.8.2, DC 9.3): joined then invited members with their names, updated
/// once per frame, and labelled "Loading all members" while the list is partial, so a lazily loaded room never
/// presents part of its members as all of them (STARTUP-09).
///
/// ```swift
/// let members = MemberListViewController(scheduler: scheduler)
/// members.show(MemberListModel(room: room, reader: pool, feed: feed, scheduler: scheduler))
/// ```
package final class MemberListViewController: NSViewController, FrameClient {
    /// The row height.
    package static let rowHeight: CGFloat = 32

    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The scroll view.
    private let scrollView = NSScrollView()
    /// The table.
    package let table = RoomListTableView(identifier: "members")
    /// The coverage line.
    private let status = RowTextView()
    /// The list shown.
    private var model: MemberListModel?
    /// The members the table shows.
    package private(set) var displayed: [MemberListItem] = []
    /// The coverage line's text, if any.
    package private(set) var statusText: String?
    /// Whether a frame is asked for.
    private var frameRequest = ControllerFrameRequest.idle

    /// A member list applying at `scheduler`'s frames.
    package init(scheduler: any FrameScheduling) {
        self.scheduler = scheduler
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Builds the table and the coverage line.
    package override func loadView() {
        scrollView.hasVerticalScroller = true
        scrollView.documentView = table
        table.rowHeight = Self.rowHeight
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(L10n.memberListLabel())
        let container = NSView()
        container.addSubview(status)
        container.addSubview(scrollView)
        view = container
    }

    /// Frames the coverage line and the list.
    package override func viewDidLayout() {
        super.viewDidLayout()
        let height: CGFloat = statusText == nil ? 0 : 22
        status.frame = NSRect(x: 0, y: view.bounds.height - height, width: view.bounds.width, height: height)
        scrollView.frame = NSRect(x: 0, y: 0, width: view.bounds.width, height: view.bounds.height - height)
    }

    /// The list shown, if any (tests and diagnostics: what the list asked for and which read it shows).
    package var shownModel: MemberListModel? {
        model
    }

    /// Shows `model`'s members.
    package func show(_ model: MemberListModel) {
        self.model = model
        displayed = []
        table.reloadData()
        requestFrame()
    }

    /// Applies the model's members and coverage.
    package func frame(_ tick: FrameTick) {
        frameRequest = .idle
        guard let model else {
            return
        }
        let content = withObservationTracking {
            model.content
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
        let items = Self.items(of: content)
        showStatus(Self.coverage(of: content))
        guard items != displayed else {
            return
        }
        let diff = ListDiffer.diff(from: displayed, to: items)
        let plan = TableUpdatePlan(from: displayed.map(\.id), to: items.map(\.id), diff: diff)
        displayed = items
        table.beginUpdates()
        plan.apply(to: table)
        table.endUpdates()
        table.reloadData(forRowIndexes: IndexSet(plan.updates), columnIndexes: IndexSet(integer: 0))
    }

    /// The members of a content state.
    private static func items(of content: MemberListContent) -> [MemberListItem] {
        switch content {
        case .loaded(let output), .failedKeeping(let output, _): output.items
        case .loading, .failed: []
        }
    }

    /// The coverage of a content state.
    private static func coverage(of content: MemberListContent) -> MemberListCoverage {
        switch content {
        case .loaded(let output), .failedKeeping(let output, _): output.coverage
        case .loading, .failed: .notLoaded
        }
    }

    /// Shows "Loading all members" while the list is partial.
    private func showStatus(_ coverage: MemberListCoverage) {
        let text: String? =
            switch coverage {
            case .partial: L10n.memberListPartial()
            case .complete, .notLoaded: nil
            }
        guard text != statusText else {
            return
        }
        statusText = text
        status.show(text.map { [RowLine(text: $0, frame: NSRect(x: 12, y: 3, width: max(view.bounds.width - 24, 0), height: 16), style: .secondary)] } ?? [])
        status.setAccessibilityElement(text != nil)
        status.setAccessibilityRole(.staticText)
        status.setAccessibilityLabel(text)
        view.needsLayout = true
    }

    /// Asks for one frame unless one is asked for.
    private func requestFrame() {
        guard case .idle = frameRequest else {
            return
        }
        frameRequest = .pending
        scheduler.requestFrame(for: self)
    }
}

/// The table's data and row views.
extension MemberListViewController: NSTableViewDataSource, NSTableViewDelegate {
    /// The members shown.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        displayed.count
    }

    /// A member row: name, and "invited" for invited members.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard displayed.indices.contains(row) else {
            return nil
        }
        let member = displayed[row]
        let view = tableView.makeView(withIdentifier: MemberRowView.reuseIdentifier, owner: nil) as? MemberRowView ?? MemberRowView()
        let name = SenderText.text(of: member.label).revealForDisplay()
        let detail: String =
            switch member.membership {
            case .invite: L10n.memberListInvited()
            case .join, .knock, .leave, .ban, .unknown: ""
            }
        view.show(name: name, detail: detail)
        return view
    }

    /// Rows have no cell views.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        nil
    }
}

/// One member row: the name and a detail, read together by VoiceOver.
final class MemberRowView: NSTableRowView {
    /// The reuse identifier.
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("members.row")

    /// The texts.
    private let texts = RowTextView()
    /// The name.
    private var name = ""
    /// The detail.
    private var detail = ""
    /// The element VoiceOver reads for the member.
    let target = RowPressTarget()

    /// An empty row.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        addSubview(texts)
        // VoiceOver reads the member through the row's target (`RowPressTarget`); the row view, which AppKit serves as
        // the row's cell, reads nothing itself.
        target.install(in: self)
        target.role = .staticText
        target.read = { [weak self] in self?.spoken }
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Texts are framed from the top.
    override var isFlipped: Bool {
        true
    }

    /// Shows a member.
    func show(name: String, detail: String) {
        self.name = name
        self.detail = detail
        needsLayout = true
    }

    /// Frames the texts.
    override func layout() {
        super.layout()
        texts.frame = bounds
        texts.show([
            RowLine(text: name, frame: NSRect(x: 12, y: 7, width: max(bounds.width - 100, 0), height: 18), style: .summary),
            RowLine(text: detail, frame: NSRect(x: bounds.width - 84, y: 7, width: 72, height: 18), style: .secondary, alignment: .trailing),
        ])
    }

    /// The member's name and detail, as VoiceOver reads them.
    var spoken: String {
        detail.isEmpty ? name : "\(name), \(detail)"
    }
}
