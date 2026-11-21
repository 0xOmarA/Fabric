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
    /// The clear space between a switch's labels and the control.
    private static let switchGap: CGFloat = 12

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
        in row: NSView, mark: NSView, side: CGFloat, gap: CGFloat, label: NSView, capHeight: CGFloat, help: NSView?, accessory: NSStackView
    ) {
        mark.translatesAutoresizingMaskIntoConstraints = false
        accessory.orientation = .horizontal
        accessory.spacing = chipGap
        accessory.translatesAutoresizingMaskIntoConstraints = false
        let text = AppKitFormLayout.column([label] + [help].compactMap { $0 } + [accessory], spacing: labelGap)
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
            text.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -switchGap),
            toggle.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            toggle.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
    }
}
