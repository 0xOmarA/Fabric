package import AppKit
package import SwiftUI

/// Native compact forms inside a confirmation or a popover card.
@MainActor
package enum AppKitFormAccessoryRows {
    /// Installs a warning, its optional fix and a secondary choice under its wrapped sentence.
    package static func installReason(
        in row: NSView, width: CGFloat, glyph: NSView, sentence: NSTextField, checkbox: NSView, fix: NSButton?
    ) {
        row.translatesAutoresizingMaskIntoConstraints = false
        let textInset: CGFloat = 22
        let actionGap: CGFloat = 12
        for view in [glyph, sentence, checkbox] + [fix].compactMap({ $0 }) {
            row.addSubview(view)
        }
        var constraints = [
            row.widthAnchor.constraint(equalToConstant: width),
            glyph.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            glyph.topAnchor.constraint(equalTo: row.topAnchor, constant: 3),
            sentence.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: textInset),
            sentence.topAnchor.constraint(equalTo: row.topAnchor),
            checkbox.leadingAnchor.constraint(equalTo: sentence.leadingAnchor),
            checkbox.topAnchor.constraint(equalTo: sentence.bottomAnchor, constant: 6),
            checkbox.bottomAnchor.constraint(equalTo: row.bottomAnchor),
        ]
        if let fix {
            constraints += [
                fix.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                fix.topAnchor.constraint(equalTo: row.topAnchor),
                sentence.trailingAnchor.constraint(lessThanOrEqualTo: fix.leadingAnchor, constant: -actionGap),
            ]
        } else {
            constraints.append(sentence.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        sentence.preferredMaxLayoutWidth = width - textInset - (fix.map { $0.intrinsicContentSize.width + actionGap } ?? 0)
    }

    /// Places the request field over a single trailing action in the C66 popover card.
    package static func installRequest(in root: NSView, field: NSView, action: NSView) {
        let inset: CGFloat = 16
        root.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(field)
        root.addSubview(action)
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 300),
            field.topAnchor.constraint(equalTo: root.topAnchor, constant: inset),
            field.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            field.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
            action.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 12),
            action.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            action.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -inset),
        ])
    }
}

/// A compact Settings card entry with a decorative leading symbol and a labelled trailing control.
package struct FormLabelAccessoryRow<Label: View, Accessory: View>: View {
    /// The contextual symbol, when the app's catalogue supplies it.
    private let symbol: NSImage?
    /// The decorative ink of the symbol.
    private let ink: Color
    /// The title using the form's existing type role.
    private let label: Label
    /// The existing native control for this title.
    private let accessory: Accessory

    /// Places the label and native accessory in a single card row.
    package init(symbol: NSImage?, ink: Color, @ViewBuilder label: () -> Label, @ViewBuilder accessory: () -> Accessory) {
        self.symbol = symbol
        self.ink = ink
        self.label = label()
        self.accessory = accessory()
    }

    /// The control moves below its label when the two cannot share a line at their natural widths.
    package var body: some View {
        FormStatusAction(placement: .trailingWhenFits, action: accessory) {
            HStack(alignment: .top, spacing: SettingsListCardMetrics.inlineGap) {
                Image(nsImage: symbol ?? NSImage()).renderingMode(.template)
                    .foregroundStyle(ink).frame(width: 20, height: 20).accessibilityHidden(true)
                label.fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
