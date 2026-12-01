package import AppKit

/// One filter option and its current state. The host decides which leaf IDs the choice affects.
package struct ActivityFacetOption {
    package var id: String
    package var title: String
    package var state: NSControl.StateValue
    package var indentation: Int
    package var isEnabled: Bool
    package var expanded: Bool?

    package init(id: String, title: String, state: NSControl.StateValue = .off, indentation: Int = 0, isEnabled: Bool = true, expanded: Bool? = nil) {
        self.id = id
        self.title = title
        self.state = state
        self.indentation = indentation
        self.isEnabled = isEnabled
        self.expanded = expanded
    }
}

/// Check and disclosure are separate native controls, including for a mixed parent.
package final class ActivityFacetChecklist: NSView {
    package var onCheck: (String) -> Void = { _ in }
    package var onDisclosure: (String) -> Void = { _ in }
    private let stack = NSStackView()
    private var choices: [String: Choice] = [:]
    private var ordered: [Choice] = []
    private var rowHeight: CGFloat = 26

    package override init(frame: CGRect) {
        super.init(frame: frame)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Notification types")
    }

    package required init?(coder: NSCoder) { nil }

    /// Reuses controls by ID so a checked filter keeps its own keyboard position.
    package func show(_ options: [ActivityFacetOption], style: ActivityFeedStyle = .system) {
        rowHeight = max(26, 16 + style.font(13).pointSize)
        let ids = Set(options.map(\.id))
        for id in Array(choices.keys) where !ids.contains(id) {
            if let view = choices.removeValue(forKey: id) { self.remove(view) }
        }
        let views = options.map { option in
            let choice = choices[option.id] ?? makeChoice(id: option.id)
            choice.show(option, font: style.font(13), height: rowHeight)
            return choice
        }
        if ordered != views {
            ordered.forEach { remove($0) }
            views.forEach { view in
                stack.addArrangedSubview(view)
                view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            ordered = views
        }
        invalidateIntrinsicContentSize()
    }

    package override var intrinsicContentSize: CGSize {
        let height = CGFloat(ordered.count) * rowHeight + CGFloat(max(0, ordered.count - 1)) * stack.spacing
        return CGSize(width: NSView.noIntrinsicMetric, height: height)
    }

    private func remove(_ view: Choice) {
        stack.removeArrangedSubview(view)
        view.removeFromSuperview()
    }

    private func makeChoice(id: String) -> Choice {
        let choice = Choice()
        choice.checkAction = { [weak self] in self?.onCheck(id) }
        choice.disclosureAction = { [weak self] in self?.onDisclosure(id) }
        choices[id] = choice
        return choice
    }

    private final class Choice: NSView {
        var checkAction: () -> Void = {}
        var disclosureAction: () -> Void = {}
        private let check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        private let disclosure = NSButton(title: "", target: nil, action: nil)
        private var indentation: CGFloat = 0
        private var rowHeight: CGFloat = 26

        init() {
            super.init(frame: .zero)
            check.allowsMixedState = true
            check.target = self
            check.action = #selector(toggled)
            disclosure.imagePosition = .imageOnly
            disclosure.isBordered = false
            disclosure.target = self
            disclosure.action = #selector(disclosed)
            addSubview(check)
            addSubview(disclosure)
        }

        required init?(coder: NSCoder) { nil }

        override var intrinsicContentSize: CGSize { CGSize(width: NSView.noIntrinsicMetric, height: rowHeight) }

        func show(_ item: ActivityFacetOption, font: NSFont, height: CGFloat) {
            rowHeight = height
            indentation = CGFloat(max(0, item.indentation)) * 16
            check.title = item.title
            check.font = font
            check.state = item.state
            check.isEnabled = item.isEnabled
            disclosure.isHidden = item.expanded == nil
            let expanded = item.expanded == true
            disclosure.setAccessibilityLabel(expanded ? "Collapse \(item.title)" : "Expand \(item.title)")
            disclosure.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.forward", accessibilityDescription: nil)
            invalidateIntrinsicContentSize()
            needsLayout = true
        }

        override func layout() {
            super.layout()
            let hasDisclosure = !disclosure.isHidden
            let gap: CGFloat = hasDisclosure ? 26 : 0
            let rtl = userInterfaceLayoutDirection == .rightToLeft
            let width = max(0, bounds.width - indentation - gap)
            check.frame = CGRect(x: rtl ? gap : indentation, y: 0, width: width, height: bounds.height)
            disclosure.frame = CGRect(x: rtl ? 0 : bounds.width - 24, y: 0, width: 24, height: bounds.height)
        }

        @objc private func toggled() { checkAction() }
        @objc private func disclosed() { disclosureAction() }
    }
}
