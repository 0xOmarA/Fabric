package import AppKit

/// The measured AppKit choice rows in native forms (DESIGN.md C69).
@MainActor
package enum AppKitChoiceRows {
    /// The size of the leading switch symbol within its column.
    package static let switchSymbolSize: CGFloat = 14
    /// The space between a row title and its help.
    private static let labelGap: CGFloat = 2
    /// The space before the radio row's accessory chips.
    private static let accessoryGap: CGFloat = 6
    /// The gap between accessory chips.
    private static let chipGap: CGFloat = 4
    /// The symbol column in a switch row.
    private static let symbolWidth: CGFloat = 18
    /// The space from a switch row's symbol to the title.
    private static let symbolGap: CGFloat = 8

    /// The space from a dialog radio to its words.
    package static let dialogMarkGap: CGFloat = 12
    /// The space between a dialog radio's words and its second line.
    package static let dialogLineGap: CGFloat = 4
    /// Caps long space names so one chip cannot take the whole row.
    package static let spaceNameMaximum: CGFloat = 120
    /// The Add action attached to a space rule.
    private static let addSpaceSide: CGFloat = 24
    /// Reserves room for the Add action beside the spaces in a standard sheet.
    private static let spacesStripMaximum: CGFloat = 380
    /// The space between the access question and its radio group.
    package static let joinRuleQuestionGap: CGFloat = 10

    /// The access question above its radio group.
    package static func joinRuleGroup(question: NSView, list: NSView, gap: CGFloat = joinRuleQuestionGap) -> NSStackView {
        AppKitFormLayout.column([question, list], spacing: gap)
    }

    /// Keeps the selected spaces and the native Add action under the selected rule's description.
    package static func joinRuleAccessories(chips: [NSView], add: NSView) -> NSStackView {
        add.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            add.widthAnchor.constraint(equalToConstant: addSpaceSide),
            add.heightAnchor.constraint(equalToConstant: addSpaceSide),
        ])
        let strip = choiceStrip(chips)
        let width = strip.fittingSize.width
        if width <= spacesStripMaximum {
            strip.addArrangedSubview(add)
            return strip
        }
        strip.translatesAutoresizingMaskIntoConstraints = true
        let height = PeopleTokenLayout.height
        strip.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let scroll = NSScrollView()
        scroll.scrollerStyle = .overlay
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = strip
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: spacesStripMaximum),
            scroll.heightAnchor.constraint(equalToConstant: height),
        ])
        return choiceStrip([scroll, add])
    }

    /// Places native accessories along the same baseline beneath the radio label.
    private static func choiceStrip(_ views: [NSView]) -> NSStackView {
        let strip = NSStackView(views: views)
        strip.orientation = .horizontal
        strip.alignment = .centerY
        strip.spacing = chipGap
        strip.translatesAutoresizingMaskIntoConstraints = false
        return strip
    }

    /// An inline validation message below the allow-list controls.
    package static func joinRuleProblem(controls: NSView, notice: NSView) -> NSStackView {
        AppKitFormLayout.column([controls, notice], spacing: accessoryGap)
    }

    /// Keeps a named radio group's rows in order in the form column.
    package static func installList(in list: NSStackView, rows: [NSView], spacing: CGFloat) {
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = spacing
        list.translatesAutoresizingMaskIntoConstraints = false
        rows.forEach(list.addArrangedSubview)
    }

    /// Places the supplied native radio on the title's first line and aligns help and accessories with that title.
    package static func installRadio(
        in row: NSView, mark: NSView, side: CGFloat, gap: CGFloat, label: NSView, capHeight: CGFloat, help: NSView?, accessory: NSStackView,
        lineGap: CGFloat? = nil
    ) {
        mark.translatesAutoresizingMaskIntoConstraints = false
        accessory.orientation = .horizontal
        accessory.spacing = chipGap
        accessory.translatesAutoresizingMaskIntoConstraints = false
        let text = AppKitFormLayout.column([label] + [help].compactMap { $0 } + [accessory], spacing: labelGap)
        text.setCustomSpacing(lineGap ?? labelGap, after: label)
        text.setCustomSpacing(accessoryGap, after: help ?? label)
        row.addSubview(mark)
        row.addSubview(text)
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            mark.widthAnchor.constraint(equalToConstant: side),
            mark.heightAnchor.constraint(equalToConstant: side),
            mark.centerYAnchor.constraint(equalTo: label.firstBaselineAnchor, constant: -capHeight / 2),
            text.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: gap),
            text.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor),
            text.topAnchor.constraint(equalTo: row.topAnchor),
            text.bottomAnchor.constraint(equalTo: row.bottomAnchor)
        ])
    }

    /// Loads the switch's own slot without drawing a falsely confirmed Off value.
    package static func switchPlaceholder(label: String, ink: @escaping (NSAppearance) -> NSColor) -> SkeletonPlaceholderView {
        let size = FormSwitchControl.size
        let frame = CGRect(origin: .zero, size: size)
        return SkeletonPlaceholderView(shapes: [.init(frame: frame, radius: size.height / 2)], fade: .none, label: label, frame: frame, ink: ink)
    }

    /// Places the optional symbol beside the title and the native switch at the trailing edge.
    package static func installSwitch(in row: NSView, symbol: NSView?, title: NSView, help: NSView?, toggle: NSView) {
        toggle.translatesAutoresizingMaskIntoConstraints = false
        let text = AppKitFormLayout.column([title] + [help].compactMap { $0 }, spacing: labelGap)
        row.addSubview(text)
        row.addSubview(toggle)
        if let symbol {
            symbol.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(symbol)
            NSLayoutConstraint.activate([
                symbol.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                symbol.centerYAnchor.constraint(equalTo: title.centerYAnchor),
                symbol.widthAnchor.constraint(equalToConstant: symbolWidth)
            ])
        }
        let leading = symbol?.trailingAnchor ?? row.leadingAnchor
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leading, constant: symbol == nil ? 0 : symbolGap),
            text.topAnchor.constraint(equalTo: row.topAnchor),
            text.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            text.trailingAnchor.constraint(equalTo: toggle.leadingAnchor, constant: -FormSectionMetrics.switchGap),
            toggle.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            toggle.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            toggle.widthAnchor.constraint(equalToConstant: FormSwitchControl.size.width),
            toggle.heightAnchor.constraint(equalToConstant: FormSwitchControl.size.height),
            row.heightAnchor.constraint(greaterThanOrEqualTo: toggle.heightAnchor),
        ])
        if let help {
            let measure = help.widthAnchor.constraint(equalTo: text.widthAnchor)
            measure.priority = .defaultHigh
            measure.isActive = true
        }
    }
}
