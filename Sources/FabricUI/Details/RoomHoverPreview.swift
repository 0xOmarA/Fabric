package import AppKit
internal import FabricComponents
internal import FabricStrings

/// A compact room preview over a transcript link, using only details the account already has.
package final class RoomHoverPreviewController: NSViewController {
    private let name: String
    private let members: Int?
    private let lastActivity: String?
    private let open: @MainActor () -> Void

    package init(name: String, members: Int?, lastActivity: String?, open: @escaping @MainActor () -> Void) {
        self.name = name
        self.members = members
        self.lastActivity = lastActivity
        self.open = open
        super.init(nibName: nil, bundle: nil)
    }

    package required init?(coder: NSCoder) { nil }

    override package func loadView() {
        let title = line(name, icon: .number, font: FabricFont.font(size: 16, weight: .semibold, design: .standard), ink: .bodyText)
        let count = members.map { $0 == 1 ? L10n.searchMembersOne() : L10n.searchMembersMany(count: $0) }
        let button = FormKit.button(L10n.directoriesPageViewRoom(), style: .outlined)
        button.target = self
        button.action = #selector(openRoom)
        button.setVoiceOverLabel(L10n.directoriesPageViewRoom())

        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        content.addArrangedSubview(title)
        content.setCustomSpacing(11, after: title)
        if let count { content.addArrangedSubview(line(count, icon: .person2)) }
        if let lastActivity { content.addArrangedSubview(line(lastActivity, icon: .clock)) }
        if let last = content.arrangedSubviews.last { content.setCustomSpacing(12, after: last) }
        content.addArrangedSubview(button)
        let width: CGFloat = 320
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: width),
            title.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -36),
            button.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -36),
        ])
        view = content
        preferredContentSize = NSSize(width: width, height: content.fittingSize.height)
    }

    private func line(_ text: String, icon: SymbolName, font: NSFont = DetailsType.row, ink: ColourRole = .metaText) -> NSStackView {
        let glyph = DetailsGlyphs.decorativeView(FabricSymbol.image(SymbolUse(icon, 16)))
        glyph.contentTintColor = FabricColor.color(ink)
        glyph.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([glyph.widthAnchor.constraint(equalToConstant: 18), glyph.heightAnchor.constraint(equalToConstant: 18)])
        let label = detailsLabel(text, font: font)
        label.textColor = FabricColor.color(ink)
        let row = NSStackView(views: [glyph, label])
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    @objc private func openRoom() { open() }
}
