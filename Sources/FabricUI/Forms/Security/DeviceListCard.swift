package import FabricPresentation
internal import FabricCore
package import Foundation
package import SwiftUI
internal import AppKit

/// One row of the devices list (DESIGN.md 3.14.13): the device's glyph, its name, "This Mac" or when it was last seen,
/// and whether its owner cross-signed it.
nonisolated package struct DeviceRowContent: Sendable, Equatable, Identifiable {
    /// The device's ID.
    package let id: String
    /// The name the row shows.
    package let name: String
    /// The line under the name.
    package let detail: String
    /// The device's glyph.
    package let glyph: DeviceGlyph
    /// Whether the seal shows: the account's owner cross-signed this device.
    package let isVerified: Bool
    /// Whether this is This Mac.
    package let isCurrent: Bool

    /// The row of `session` at `now`, `verified` when its owner cross-signed it. A device with no display name shows its
    /// device ID as its name; a listed device the server never saw shows no time, only its device ID.
    package init(_ session: DeviceSession, verified: Bool, now: Date, locale: Locale = .autoupdatingCurrent) {
        id = session.id.rawValue
        let typed = session.name?.revealForDisplay()
        name = typed.flatMap { $0.isEmpty ? nil : $0 } ?? session.id.rawValue
        glyph = DeviceGlyph(name: typed)
        isVerified = verified
        isCurrent = session.isCurrent
        if session.isCurrent {
            detail = DeviceListCopy.thisMac
        } else if let seen = session.lastSeen {
            detail = DeviceListCopy.lastSeen(seen, now: now, locale: locale)
        } else {
            detail = session.id.rawValue
        }
    }
}

/// The words of the devices list.
nonisolated package enum DeviceListCopy {
    /// This Mac's detail line.
    package static let thisMac = "This Mac"
    /// Rename….
    package static let rename = "Rename…"
    /// Sign Out… for another device on a legacy server.
    package static let signOut = "Sign Out…"
    /// Get Sign-In Code….
    package static let getSignInCode = "Get Sign-In Code…"
    /// The seal's tooltip.
    package static let verifiedHelp = "Verified"
    /// A read failure.
    package static let readFailed = "Fabric couldn't load your devices."
    /// The read failure's retry.
    package static let tryAgain = "Try Again"

    /// "Last seen 2 days ago" for a device last seen at `seen`, read at `now`: under a minute "Last seen just now".
    package static func lastSeen(_ seen: Date, now: Date, locale: Locale) -> String {
        guard now.timeIntervalSince(seen) >= 60 else {
            return "Last seen just now"
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return "Last seen " + formatter.localizedString(for: seen, relativeTo: now)
    }
}

/// How the selected row's fill follows the window (3.14.13: the system's selected-content fill while the window is key,
/// the unemphasised fill otherwise).
nonisolated package enum DeviceSelectionEmphasis: Sendable, Equatable {
    /// The window's own key state decides.
    case followWindow
    /// Drawn as in a key window (renders).
    case key
    /// Drawn as in a window that is not key (renders).
    case notKey
}

/// What the list shows.
nonisolated package enum DeviceListCardState: Sendable, Equatable {
    /// The first read runs: two skeleton rows.
    case loading
    /// The rows, This Mac first.
    case listed([DeviceRowContent])
    /// The read failed: 3.21's sentence with Try Again under the card.
    case failed
}

/// What the buttons under the list do.
nonisolated package enum DeviceListAction: Sendable, Equatable {
    /// Rename… the device.
    case rename(String)
    /// Sign Out… the device.
    case signOut(String)
    /// Get Sign-In Code….
    case getSignInCode
    /// Read the list again.
    case retry
}

/// The devices list of Settings › account › Devices (3.14.13, 3.24.3): a bordered card as wide as the measure (12 pt
/// radius, 1 pt `hairline`), 52 pt rows separated by hairlines inset 56 pt, This Mac first; each row a 32 pt
/// `glyphTileFill` tile (radius 8) with the device's glyph at 17 pt, 12 pt, the name in 14 pt Semibold over the detail in
/// 13 pt `metaText`, and the 13 pt seal in `accent` trailing for a cross-signed device. The selected row takes the
/// system's selected-content fill with white text, as Slack's modal lists do (`preferences/027`). The list takes keyboard
/// focus as a list does, by click or Tab, and the Up and Down arrows move the selection, so Rename… and Sign Out… are
/// reachable without a pointer; VoiceOver selects a row with its press action. Under the card,
/// Rename… and, for another device, Sign Out…, side by side at their natural width, 8 pt apart; under them, at the
/// leading inset, Get Sign-In Code… when its gate holds (3.14.14).
///
/// ```swift
/// DeviceListCard(state: .listed(rows), selection: $selected, signOut: .native, signInCode: true) { action in … }
/// ```
package struct DeviceListCard: View {
    /// What the list shows.
    let state: DeviceListCardState
    /// The selected device's ID.
    @Binding var selection: String?
    /// Whether another device's sign-out is offered under the card.
    let offersSignOut: Bool
    /// Whether Get Sign-In Code… is drawn (3.14.14's gate).
    let offersSignInCode: Bool
    /// How the selection's fill follows the window.
    let emphasis: DeviceSelectionEmphasis
    /// Carries a button's request out.
    let perform: (DeviceListAction) -> Void
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast
    /// Whether the window is key.
    @Environment(\.controlActiveState) private var activeState
    /// Whether the list has keyboard focus.
    @FocusState private var focused: Bool

    /// A list card.
    package init(
        state: DeviceListCardState, selection: Binding<String?>, offersSignOut: Bool, offersSignInCode: Bool, emphasis: DeviceSelectionEmphasis = .followWindow,
        perform: @escaping (DeviceListAction) -> Void
    ) {
        self.state = state
        _selection = selection
        self.offersSignOut = offersSignOut
        self.offersSignInCode = offersSignInCode
        self.emphasis = emphasis
        self.perform = perform
    }

    /// A row's height (3.14.13).
    package static let rowHeight: CGFloat = 52
    /// The tile's side.
    package static let tileSide: CGFloat = 32
    /// The hairlines' leading inset: the text's leading edge.
    package static let separatorInset: CGFloat = 56

    /// The card, then its buttons.
    package var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            card
            buttons
            if offersSignInCode {
                Button(DeviceListCopy.getSignInCode) { perform(.getSignInCode) }.buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(DeviceListCopy.getSignInCode).padding(.top, 4)
            }
        }
        .frame(maxWidth: PreferencesRows.measure, alignment: .leading)
    }

    /// The bordered list.
    private var card: some View {
        VStack(spacing: 0) {
            switch state {
            case .loading:
                skeleton
                separator
                skeleton
            case .failed:
                PrefsText(DeviceListCopy.readFailed, role: .prefsDescription, colour: .fixed(.prefsDescriptionText)).frame(maxWidth: .infinity, minHeight: 64)
            case .listed(let rows):
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    rowView(row)
                    if index < rows.count - 1 {
                        separator.opacity(selection == row.id || selection == rows[index + 1].id ? 0 : 1)
                    }
                }
            }
        }
        .frame(maxWidth: PreferencesRows.measure)
        .background(colour(.cardBackground))
        .clipShape(RoundedRectangle(cornerRadius: FabricMetric[.bannerRadius], style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FabricMetric[.bannerRadius], style: .continuous).strokeBorder(colour(.hairline), lineWidth: 1))
        .focusable(!listedRows.isEmpty, interactions: .edit)
        .focused($focused)
        .onMoveCommand { direction in
            switch direction {
            case .up: selection = Self.selection(after: selection, moving: -1, in: listedRows)
            case .down: selection = Self.selection(after: selection, moving: 1, in: listedRows)
            default: break
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// The rows the list shows, empty while it loads or after a failed read.
    private var listedRows: [DeviceRowContent] {
        if case .listed(let rows) = state { rows } else { [] }
    }

    /// The selection after an arrow key moves it `step` rows from `current` in `rows`: with nothing selected Down selects
    /// the first row and Up the last, and the selection stops at either end, as a list's does.
    package static func selection(after current: String?, moving step: Int, in rows: [DeviceRowContent]) -> String? {
        guard !rows.isEmpty else {
            return current
        }
        guard let index = rows.firstIndex(where: { $0.id == current }) else {
            return step > 0 ? rows[0].id : rows[rows.count - 1].id
        }
        return rows[min(max(index + step, 0), rows.count - 1)].id
    }

    /// A hairline inset to the rows' text.
    private var separator: some View {
        Rectangle().fill(colour(.hairline)).frame(height: 1).padding(.leading, Self.separatorInset)
    }

    /// A loading row ([C38]): the tile and two bars in `skeleton`.
    private var skeleton: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(colour(.skeleton)).frame(width: Self.tileSide, height: Self.tileSide)
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(colour(.skeleton)).frame(width: 140, height: 10)
                Capsule().fill(colour(.skeleton)).frame(width: 90, height: 8)
            }
            Spacer()
        }
        .padding(.horizontal, 12).frame(height: Self.rowHeight)
        .accessibilityHidden(true)
    }

    /// Whether the selection draws emphasised.
    private var isEmphasised: Bool {
        switch emphasis {
        case .key: true
        case .notKey: false
        case .followWindow: activeState == .key || activeState == .active
        }
    }

    /// One device.
    private func rowView(_ row: DeviceRowContent) -> some View {
        let selected = selection == row.id
        let onSelection = selected && isEmphasised
        let text = onSelection ? Self.system(.alternateSelectedControlText) : colour(.bodyText)
        let detail = onSelection ? Self.system(.alternateSelectedControlText).opacity(0.85) : colour(.metaText)
        return HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(onSelection ? Self.system(.alternateSelectedControlText).opacity(0.18) : colour(.glyphTileFill))
                .frame(width: Self.tileSide, height: Self.tileSide)
                .overlay(deviceGlyph(row.glyph, onSelection: onSelection))
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name).font(Font(FabricFont.font(size: Self.nameSize, weight: .semibold, design: .standard))).foregroundStyle(text).lineLimit(1)
                    .truncationMode(.middle)
                Text(row.detail).font(Font(FabricFont.font(size: Self.detailSize, weight: .regular, design: .standard))).foregroundStyle(detail).lineLimit(1)
            }
            Spacer(minLength: 8)
            if row.isVerified {
                symbol(SymbolUse(.checkmarkSealFill, Self.sealSize), colour: onSelection ? text : colour(.accent)).help(DeviceListCopy.verifiedHelp)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Self.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: Self.selectionRadius, style: .continuous).fill(selected ? selectionFill : Color.clear)
                .padding(.horizontal, Self.selectionInset).padding(.vertical, 2))
        .contentShape(Rectangle())
        .onTapGesture {
            selection = row.id
            focused = true
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.isVerified ? "\(row.name), \(row.detail), verified" : "\(row.name), \(row.detail)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { selection = row.id }
    }

    /// The selection's inset from the card's sides, as Slack's Preferences list selection sits inside its column.
    package static let selectionInset: CGFloat = 4
    /// The selection's corner radius.
    package static let selectionRadius: CGFloat = 8
    /// The device glyph's size (3.14.13).
    package static let glyphSize: CGFloat = 17
    /// The seal's size (3.14.5).
    package static let sealSize: CGFloat = 13
    /// The name's size.
    package static let nameSize: CGFloat = 14
    /// The detail's size.
    package static let detailSize: CGFloat = 13

    /// The selection's fill: Slack's `prefsNavSelected` blue in a key window, the unemphasised fill otherwise.
    private var selectionFill: Color {
        isEmphasised ? Color(nsColor: FabricColor.color(.fixed(.prefsNavSelected), contrast: contrast)) : Self.system(.unemphasizedSelectedContentBackground)
    }

    /// A system colour of 2.6.
    private static func system(_ colour: SystemColour) -> Color {
        Color(nsColor: colour.color)
    }

    /// The device's glyph at 17 pt, hierarchical, in `bodyText` (white on an emphasised selection).
    private func deviceGlyph(_ kind: DeviceGlyph, onSelection: Bool) -> some View {
        let ink = onSelection ? SystemColour.alternateSelectedControlText.color : FabricColor.color(.fixed(.bodyText), contrast: contrast)
        let use = SymbolUse(Self.symbolName(kind), Self.glyphSize, rendering: .hierarchical)
        return Image(nsImage: FabricSymbol.image(use, hierarchicalColour: ink) ?? NSImage()).accessibilityHidden(true)
    }

    /// `use` drawn in `colour`.
    private func symbol(_ use: SymbolUse, colour: Color) -> some View {
        Image(nsImage: FabricSymbol.image(use) ?? NSImage()).renderingMode(.template).foregroundStyle(colour).accessibilityHidden(true)
    }

    /// The symbol of `kind` (3.14.1).
    package static func symbolName(_ kind: DeviceGlyph) -> SymbolName {
        switch kind {
        case .laptop: .laptopcomputer
        case .desktop: .desktopcomputer
        case .phone: .iphone
        }
    }

    /// Rename… and Sign Out… for the selection, or Try Again after a failed read.
    @ViewBuilder private var buttons: some View {
        switch state {
        case .failed:
            Button(DeviceListCopy.tryAgain) { perform(.retry) }.buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(DeviceListCopy.tryAgain)
        case .loading:
            EmptyView()
        case .listed(let rows):
            if let selected = rows.first(where: { $0.id == selection }) {
                HStack(spacing: 8) {
                    Button(DeviceListCopy.rename) { perform(.rename(selected.id)) }.buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(DeviceListCopy.rename)
                    if offersSignOut, !selected.isCurrent {
                        Button(DeviceListCopy.signOut) { perform(.signOut(selected.id)) }.buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(DeviceListCopy.signOut)
                    }
                }
            }
        }
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}
