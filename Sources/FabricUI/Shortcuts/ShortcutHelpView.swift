internal import FabricComponents
internal import FabricStrings
internal import AppKit
package import Combine
package import SwiftUI

/// What the shortcuts panel's search field holds, shared between the field and the list.
package final class ShortcutPanelQuery: ObservableObject {
    /// The typed words; empty lists every shortcut.
    @Published package var text = ""

    /// An empty search.
    package init() {}
}

/// The keyboard shortcut panel as Slack's right-hand Keyboard Shortcuts pane lists it: the toggle line, then each
/// section's heading and ruled rows, its keys as caps at the trailing edge.
package struct ShortcutHelpView: View {
    /// Slack's list measurements.
    package enum Metrics {
        /// The rows', headings' and toggle line's side inset.
        static let inset: CGFloat = 16
        /// Space over the toggle line.
        static let top: CGFloat = 15
        /// The toggle line's height.
        static let hintHeight: CGFloat = 25
        /// Space between the toggle line's caps and its words.
        static let hintGap: CGFloat = 8
        /// How far the toggle line's caps sit over its middle.
        static let hintCapRise: CGFloat = 2
        /// How far the toggle line's words sit over its middle.
        static let hintTextRise: CGFloat = 1.5
        /// Space over the first heading.
        static let firstHeadingTop: CGFloat = 24
        /// Space over every later heading.
        static let headingTop: CGFloat = 32
        /// A heading's line.
        static let headingLine: CGFloat = 22.5
        /// Space between a heading and its rule.
        static let headingBottom: CGFloat = 4
        /// A row title's line.
        static let titleLine: CGFloat = 22
        /// Space over and under a row's title.
        static let titlePadding: CGFloat = 12
        /// Space either side of each cap.
        static let capMargin: CGFloat = 4
        /// Space either side of "or".
        static let orMargin: CGFloat = 1
        /// Space under the last row.
        static let bottom: CGFloat = 32
        /// The rules' thickness.
        static let rule: CGFloat = 1
    }

    /// The same current assignments as the menu and Settings use.
    private let bindings: ShortcutBindings
    /// The words the rows are narrowed to.
    @ObservedObject private var query: ShortcutPanelQuery
    /// A new search starts at its first match, even after scrolling to the end of the full list.
    @State private var position = ScrollPosition(edge: .top)
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// A panel observing the app's live assignments, narrowed to `query`.
    package init(bindings: ShortcutBindings = .shared, query: ShortcutPanelQuery = ShortcutPanelQuery()) {
        self.bindings = bindings
        self.query = query
    }

    /// The scrolling command list.
    package var body: some View {
        let words = query.text.trimmingCharacters(in: .whitespaces)
        let rows = Self.rows(matching: words, in: ShortcutCatalog.panelRows(bindings: bindings))
        let sections = rows.reduce(into: [String]()) { sections, row in
            if !sections.contains(row.section) { sections.append(row.section) }
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                hint
                if rows.isEmpty {
                    PrefsText(L10n.shortcutsNoMatches(), role: .prefsBody, colour: .fixed(.metaText))
                        .padding(.horizontal, Metrics.inset)
                        .padding(.top, Metrics.firstHeadingTop)
                }
                ForEach(Array(sections.enumerated()), id: \.element) { index, section in
                    heading(section, first: index == 0)
                    ForEach(rows.filter { $0.section == section }) { row in
                        line(row, words: words)
                    }
                }
            }
            .padding(.top, Metrics.top)
            .padding(.bottom, Metrics.bottom)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .background(SlackScrollerInstaller())
        }
        .scrollPosition($position)
        .onChange(of: words) { position.scrollTo(edge: .top) }
        .accessibilityLabel(L10n.shortcutsTitle())
    }

    /// The rows whose title or keys hold `words`; every row for none.
    package static func rows(matching words: String, in rows: [ShortcutCatalog.Row]) -> [ShortcutCatalog.Row] {
        guard !words.isEmpty else {
            return rows
        }
        var listed = Set<String>()
        return rows.filter { row in
            guard row.title.localizedStandardContains(words) || row.keys.localizedStandardContains(words)
                || row.equivalents.contains(where: { $0.matchesSearch(words) })
                || row.caps.contains(where: { $0.joined(separator: " ").localizedStandardContains(words) })
            else { return false }
            return listed.insert(row.commandID).inserted
        }
    }

    /// "⌘ / to toggle this panel", with the keys that open the panel now; nothing while none do.
    @ViewBuilder private var hint: some View {
        if let keys = bindings.shownKeys(for: WindowShortcuts.fabricHelp).first {
            HStack(spacing: Metrics.hintGap) {
                ForEach(Array(keys.caps.enumerated()), id: \.offset) { _, key in
                    PrefsKeyCap(key, size: .hint).offset(y: -Metrics.hintCapRise)
                }
                PrefsText(L10n.shortcutsToggleHint(), role: .prefsBody, colour: .fixed(.metaText)).offset(y: -Metrics.hintTextRise)
            }
            .frame(height: Metrics.hintHeight)
            .padding(.horizontal, Metrics.inset)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(keys.display + " " + L10n.shortcutsToggleHint())
        }
    }

    /// A section's heading over its rule.
    private func heading(_ title: String, first: Bool) -> some View {
        Text(title)
            .font(Font(FabricFont.font(size: 18, weight: .black, design: .standard)))
            .foregroundStyle(colour(.bodyText))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: Metrics.headingLine, alignment: .leading)
            .padding(.bottom, Metrics.headingBottom)
            .overlay(alignment: .bottom) { rule.offset(y: Metrics.rule) }
            .padding(.bottom, Metrics.rule)
            .padding(.top, first ? Metrics.firstHeadingTop : Metrics.headingTop)
            .padding(.horizontal, Metrics.inset)
            .accessibilityAddTraits(.isHeader)
    }

    /// A shortcut's row: its title, the matched words marked, and its keys at the trailing edge over the row's rule.
    private func line(_ row: ShortcutCatalog.Row, words: String) -> some View {
        let font = FabricFont.font(size: 15, weight: .regular, design: .standard)
        let native = font.ascender - font.descender + font.leading
        let label = Text(Self.title(row.title, marking: words, contrast: contrast))
            .font(Font(font))
            .lineSpacing(max(0, Metrics.titleLine - native))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                label
                caps(of: row).fixedSize()
            }
            VStack(alignment: .trailing, spacing: 6) {
                label
                caps(of: row)
            }
        }
        .padding(.vertical, Metrics.titlePadding + max(0, Metrics.titleLine - native) / 2)
        .overlay(alignment: .bottom) { rule.offset(y: Metrics.rule) }
        .padding(.bottom, Metrics.rule)
        .padding(.horizontal, Metrics.inset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.title + ", " + row.keys)
        .accessibilityIdentifier("fabric.shortcut.help." + row.id)
    }

    /// `text` in the row ink, each case-insensitive occurrence of `words` in Slack's match colours.
    static func title(_ text: String, marking words: String, contrast: ContrastSetting) -> AttributedString {
        func colour(_ role: ColourRole) -> Color {
            Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
        }
        var shown = AttributedString(text)
        shown.foregroundColor = colour(.bodyText)
        guard !words.isEmpty else {
            return shown
        }
        var start = text.startIndex
        while let found = text.range(of: words, options: [.caseInsensitive, .diacriticInsensitive], range: start..<text.endIndex) {
            if let marked = Range(found, in: shown) {
                shown[marked].foregroundColor = colour(.searchMatchText)
                shown[marked].backgroundColor = colour(.searchMatchFill)
            }
            start = found.upperBound
        }
        return shown
    }

    /// The panel's rule.
    private var rule: some View {
        Rectangle().fill(colour(.shortcutRule)).frame(height: Metrics.rule)
    }

    /// A row's keys as caps, its shortcuts joined by "or"; "Unassigned" for none.
    @ViewBuilder
    private func caps(of row: ShortcutCatalog.Row) -> some View {
        if row.caps.isEmpty {
            PrefsText(row.keys, role: .prefsBody, colour: .fixed(.metaText)).padding(.horizontal, Metrics.capMargin)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(row.caps.enumerated()), id: \.offset) { index, shortcut in
                        if index > 0 { alternative }
                        keyGroup(shortcut)
                    }
                }
                VStack(alignment: .trailing, spacing: 4) {
                    ForEach(Array(row.caps.enumerated()), id: \.offset) { index, shortcut in
                        HStack(spacing: 0) {
                            if index > 0 { alternative }
                            keyGroup(shortcut)
                        }
                    }
                }
            }
        }
    }

    private var alternative: some View {
        PrefsText(L10n.shortcutsOr(), role: .prefsCaption, colour: .fixed(.bodyText)).padding(.horizontal, Metrics.orMargin)
    }

    private func keyGroup(_ keys: [String]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                PrefsKeyCap(key, size: .panel).padding(.horizontal, Metrics.capMargin)
            }
        }
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}
