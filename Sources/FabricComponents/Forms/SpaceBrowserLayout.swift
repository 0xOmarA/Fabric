package import AppKit

/// AppKit geometry shared by the space browser and its confirmation card.
@MainActor
package enum SpaceBrowserLayout {
    /// The browser fills its containing card up to each edge.
    package static let flatRadius: CGFloat = 0
    /// Gap between the page's group, notice and pagination rows.
    package static let groupGap: CGFloat = 12
    /// The grouped list's standard row height.
    package static let rowHeight: CGFloat = 28
    /// The group's continuous selection corners.
    package static let groupRadius: CGFloat = 6
    /// The disclosure chevron sits inside its focus ring.
    package static let groupInset: CGFloat = 4
    /// Distance from the chevron to its title.
    package static let disclosureGap: CGFloat = 6
    /// The point size of the disclosure's chevron.
    package static let chevronSize: CGFloat = 9.5
    /// The title font's point size.
    package static let groupTitleSize: CGFloat = 13
    /// Inset between the list column and the top or bottom of the document.
    private static let listInset: CGFloat = 16
    /// Maximum measure of the grouped list.
    private static let listMeasure: CGFloat = 760
    /// The listing's horizontal margin and title inset.
    private static let pageInset: CGFloat = 20
    /// The Join All band's reserved height.
    private static let bandHeight: CGFloat = 56
    /// Full height of the header with a secondary line.
    private static let headerHeight: CGFloat = 78
    /// Offset to the title's baseline centre.
    private static let titleCentre: CGFloat = 22
    /// Offset to the subtitle's baseline centre.
    private static let subtitleCentre: CGFloat = 61
    /// The close button's trailing gap and gap to title.
    private static let closeGap: CGFloat = 12
    /// The gap above the empty state.
    private static let emptyTop: CGFloat = 32
    /// The gap between the two empty state labels.
    private static let emptyGap: CGFloat = 4

    /// Installs the supplied page parts and returns the scroll view to the page's hover tracker.
    package static func install(
        in root: NSView, header: NSView, column: NSStackView, band: NSView, rule: NSView, action: NSView, windowSize: CGSize?
    ) -> NSScrollView {
        let scroll = scroller()
        let document = FlippedFormDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.addSubview(column)
        band.addSubview(rule)
        band.addSubview(action)
        for part in [header, scroll, band] { root.addSubview(part) }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: band.topAnchor),
            band.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            band.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            band.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            band.heightAnchor.constraint(equalToConstant: bandHeight),
            rule.topAnchor.constraint(equalTo: band.topAnchor),
            rule.leadingAnchor.constraint(equalTo: band.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: band.trailingAnchor),
            action.centerYAnchor.constraint(equalTo: band.centerYAnchor),
            action.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            action.leadingAnchor.constraint(greaterThanOrEqualTo: column.leadingAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: listInset),
            column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -listInset),
            column.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: listMeasure),
            column.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: pageInset),
        ])
        let width = column.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -2 * pageInset)
        width.priority = .defaultHigh
        width.isActive = true
        if let windowSize {
            root.widthAnchor.constraint(equalToConstant: windowSize.width).isActive = true
            // As tall as the list needs, up to the placement's height, after which the list scrolls inside (the owner's
            // report of 2026-11-24: no empty band under the last row); `fit` sets it as the list changes.
            let height = root.heightAnchor.constraint(equalToConstant: windowSize.height)
            height.identifier = fittedHeightIdentifier
            height.isActive = true
        }
        return scroll
    }

    /// The identifier of a sheet's height constraint that `fit` keeps to its list.
    private static let fittedHeightIdentifier = "SpaceBrowserLayout.fittedHeight"

    /// Sets `root`'s sheet height (installed with a window size) to its header, `column`'s fitting height between the
    /// list's insets and its footer band, at least one row's room and at most `cap`; nothing without a window size.
    package static func fit(_ root: NSView, column: NSView, cap: CGFloat) {
        guard let height = root.constraints.first(where: { $0.identifier == fittedHeightIdentifier }) else {
            return
        }
        let list = max(column.fittingSize.height, minimumList)
        let wanted = min(cap, (headerHeight + 2 * listInset + list + bandHeight).rounded(.up))
        if height.constant != wanted {
            height.constant = wanted
        }
    }

    /// The least room the list keeps: one directory row.
    private static let minimumList = DirectoryRoomRowLayout.regularRowHeight

    /// Arranges the title, close control, secondary line and underside rule.
    package static func installHeader(in header: NSView, title: NSView, subtitle: NSView, close: NSView, rule: NSView) {
        for part in [title, close, subtitle, rule] { header.addSubview(part) }
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: headerHeight),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: pageInset),
            title.centerYAnchor.constraint(equalTo: header.topAnchor, constant: titleCentre),
            title.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -closeGap),
            close.widthAnchor.constraint(equalToConstant: SheetShellMetrics.closeTarget),
            close.heightAnchor.constraint(equalToConstant: SheetShellMetrics.closeTarget),
            close.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -closeGap),
            AppKitFormLayout.centreClose(close, on: title),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -pageInset),
            subtitle.centerYAnchor.constraint(equalTo: header.topAnchor, constant: subtitleCentre),
            rule.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: header.bottomAnchor),
        ])
    }

    /// Places an empty-state title and explanation above the rest of the list.
    package static func empty(_ labels: [NSView]) -> NSView {
        let stack = AppKitFormLayout.column(labels, spacing: emptyGap)
        stack.alignment = .centerX
        stack.edgeInsets = NSEdgeInsets(top: emptyTop, left: 0, bottom: 0, right: 0)
        return stack
    }

    /// Centres the pagination action in the list's measure.
    package static func centeredAction(_ action: NSView) -> NSView {
        let holder = NSView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(action)
        NSLayoutConstraint.activate([
            action.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            action.topAnchor.constraint(equalTo: holder.topAnchor),
            action.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
        return holder
    }

    /// A transparent list scroller whose content begins at its top.
    static func scroller() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }
}

/// The bounded modal question about joining the listed rooms.
@MainActor
package enum SpaceJoinAllLayout {
    /// The card's width.
    package static let width: CGFloat = 480
    /// The card heading uses the C67 display measure.
    package static let titleSize: CGFloat = 22
    /// The confirmation's body and room names share the list font size.
    package static let bodySize: CGFloat = 15
    /// The card's measured corner radius.
    package static let radius: CGFloat = 8
    /// Eight visible names before the list scrolls.
    package static let listHeight = 8 * rowHeight
    /// One name's line.
    private static let rowHeight: CGFloat = 22
    /// Space above and below the names in the scrolling list.
    private static let listInset: CGFloat = 4
    /// Inset before a name in the scrolling list.
    private static let nameInset: CGFloat = 12
    /// Padding inside each side of the card.
    private static let inset: CGFloat = 28
    /// Space between the card's visible parts and between its controls.
    private static let spacing: CGFloat = 12
    /// Clearance between the centred card and its container.
    private static let verticalClearance: CGFloat = 32

    /// Installs a modal scrim and positions the card in the middle of the page.
    package static func present(card: NSView, on cover: NSView, in root: NSView) {
        cover.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(card)
        root.addSubview(cover, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            cover.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            cover.topAnchor.constraint(equalTo: root.topAnchor),
            cover.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            card.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: width),
            card.heightAnchor.constraint(lessThanOrEqualTo: cover.heightAnchor, constant: -verticalClearance),
        ])
    }

    /// Fits the current question or progress message and its available actions.
    package static func install(in surface: NSView, content: [NSView], actions: [NSView], title: String) {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [spacer] + actions)
        footer.spacing = spacing
        footer.alignment = .centerY
        footer.translatesAutoresizingMaskIntoConstraints = false
        let parts = content + [footer]
        let column = AppKitFormLayout.column(parts, spacing: spacing)
        surface.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: inset),
            column.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -inset),
            column.topAnchor.constraint(equalTo: surface.topAnchor, constant: SheetShellMetrics.padding),
            column.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -SheetShellMetrics.padding),
        ])
        for part in parts {
            part.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        surface.setAccessibilityElement(true)
        surface.setAccessibilityRole(.group)
        surface.setAccessibilitySubrole(.dialog)
        surface.setAccessibilityLabel(title)
    }

    /// A bordered, accessible room list that scrolls when it exceeds eight rows.
    package static func list(_ names: [NSView], label: String) -> NSScrollView {
        let rows = AppKitFormLayout.column(names, spacing: 0)
        rows.edgeInsets = NSEdgeInsets(top: listInset, left: nameInset, bottom: listInset, right: nameInset)
        for row in rows.arrangedSubviews {
            row.heightAnchor.constraint(equalToConstant: rowHeight).isActive = true
        }
        let document = FlippedFormDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(rows)
        let scroll = SpaceBrowserLayout.scroller()
        scroll.borderType = .lineBorder
        scroll.documentView = document
        let clip = scroll.contentView
        let content = CGFloat(names.count) * rowHeight + 2 * listInset
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            rows.topAnchor.constraint(equalTo: document.topAnchor),
            rows.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            scroll.heightAnchor.constraint(equalToConstant: min(content, listHeight)),
        ])
        scroll.setAccessibilityLabel(label)
        return scroll
    }
}
