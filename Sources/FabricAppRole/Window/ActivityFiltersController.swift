internal import AppKit
internal import FabricComponents
internal import FabricStrings
internal import FabricUI

/// A bounded popover keeps the heading visible while expanded filters scroll underneath.
final class ActivityFiltersController: NSViewController, NSSearchFieldDelegate {
    let checklist = ActivityFacetChecklist()
    var onChangePicker: () -> Void = {}
    var onSearch: (String) -> Void = { _ in }
    private let scroll = NSScrollView()
    private let explanation = NSTextField(wrappingLabelWithString: "")
    private let style: ActivityFeedStyle
    private let seeksScopes: Bool
    private let search = NSSearchField()

    init(style: ActivityFeedStyle, seeksScopes: Bool = false) {
        self.style = style
        self.seeksScopes = seeksScopes
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = ActivityInboxMetrics.filtersSize
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = NSView(frame: NSRect(origin: .zero, size: preferredContentSize))
        let heading = NSTextField(labelWithString: seeksScopes ? L10n.activityInboxScopePicker() : L10n.activityInboxFilterBy())
        heading.font = style.filterHeadingFont
        heading.textColor = style.ink
        heading.setVoiceOverRole(.headingRole)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = checklist
        checklist.autoresizingMask = .width
        let toggle = ActionButtonView(frame: .zero)
        toggle.title = seeksScopes ? L10n.activityInboxScopeBack() : L10n.activityInboxScopePicker()
        toggle.target = self
        toggle.action = #selector(changePicker)
        let stack = NSStackView(views: seeksScopes ? [heading, search, explanation, scroll, toggle] : [heading, scroll, toggle])
        if seeksScopes {
            explanation.isHidden = true
            explanation.textColor = style.metadata
            explanation.font = style.timeFont ?? style.baseFont
            explanation.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            search.placeholderString = L10n.activityInboxScopeSearch()
            search.setVoiceOverLabel(L10n.activityInboxScopeSearch())
            search.setAccessibilityIdentifier("activity-scope-search")
            search.delegate = self
            search.target = self
            search.action = #selector(searchChanged)
            search.sendsSearchStringImmediately = true
            search.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            checklist.setAccessibilityLabel(L10n.activityInboxScopePicker())
        }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = ActivityInboxMetrics.formSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let inset = ActivityInboxMetrics.formInset
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -inset),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: inset),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -inset),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    /// Updates the stable checked controls and grows only the scrollable document.
    func show(_ values: [ActivityFacetOption], emptyMessage: String = "") {
        _ = view
        explanation.stringValue = emptyMessage
        explanation.isHidden = emptyMessage.isEmpty
        checklist.show(values, style: style)
        resizeChecklist()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        resizeChecklist()
    }

    /// The clip view excludes the scroller's column when the system uses non-overlay scrollbars.
    private func resizeChecklist() {
        let size = CGSize(width: scroll.contentSize.width, height: checklist.intrinsicContentSize.height)
        if checklist.frame.size != size { checklist.setFrameSize(size) }
    }

    /// The follow-up chooser edits its search without changing the inbox's main search field.
    func controlTextDidChange(_ notification: Notification) { searchChanged() }

    @objc private func searchChanged() { onSearch(search.stringValue) }

    /// The scope picker's search field is ready when the user opens it.
    func focusSearch() { FormKit.window(of: search)?.makeFirstResponder(search) }

    @objc private func changePicker() { onChangePicker() }
}
