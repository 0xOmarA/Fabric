package import AppKit
package import FabricPresentation
package import FabricSearch
package import FabricUI

/// Edit › Search All Rooms (ES 1.8.11, SEARCH-05/08/09): one field over the account's results. Each edit of the field
/// starts a query with the next sequence number (`SearchModel`), so only the newest query's results apply; local
/// results come first with each room's coverage label, and choosing one opens an event-focused timeline.
///
/// ```swift
/// let pane = SearchPaneController(model: SearchModel(session: session, server: .available(server)), results: results)
/// pane.focusField(in: window)
/// ```
package final class SearchPaneController: NSViewController {
    /// The field's height.
    private static let fieldHeight: CGFloat = 28

    /// The account's search.
    package let model: SearchModel
    /// The results list.
    package let results: SearchResultsViewController
    /// The search field.
    package let field = NSSearchField()

    /// A pane running `model`'s queries and listing them in `results`.
    package init(model: SearchModel, results: SearchResultsViewController) {
        self.model = model
        self.results = results
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Builds the field above the results.
    package override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 600))
        field.placeholderString = AppCopy.searchPlaceholder
        field.sendsSearchStringImmediately = false
        field.target = self
        field.action = #selector(search(_:))
        container.addSubview(field)
        addChild(results)
        container.addSubview(results.view)
        results.show(model)
        view = container
    }

    /// Frames the field and the results.
    package override func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        field.frame = NSRect(x: 8, y: bounds.height - Self.fieldHeight - 8, width: max(bounds.width - 16, 0), height: Self.fieldHeight)
        results.view.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height - Self.fieldHeight - 16, 0))
    }

    /// Moves keyboard focus into the field of the pane in `window` (a view's own `window` is an unowned reference, so
    /// the caller names the window it owns).
    package func focusField(in window: NSWindow?) {
        window?.makeFirstResponder(field)
    }

    /// The scope the field searches: the account's rooms, or the conversation the toolbar's field was scoped to.
    package private(set) var scope = SearchScope.account

    /// Searches `scope` (every room of the account unless given) for `text`.
    package func search(for text: String, scope: SearchScope = .account) {
        self.scope = scope
        field.stringValue = text
        model.query(text, scope: scope)
    }

    /// The field's action: the text as it stands, in the scope searched last.
    @objc private func search(_ sender: NSSearchField) {
        model.query(sender.stringValue, scope: scope)
    }
}
