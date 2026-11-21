package import FabricPresentation
internal import FabricComponents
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
    /// The line under the name: "This Mac", when it was last seen, or its ID, with the note of an old session of this Mac.
    package private(set) var detail: String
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
        if case .oldSessionOfThisMac = session.origin {
            detail += " · " + SessionsCopy.oldSession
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
/// 13 pt `metaText`, and the 13 pt seal in `securityMark` (Slack's own blue, never the system accent) trailing for a
/// cross-signed device. The selected row takes Slack's `prefsNavSelected` fill with `prefsNavSelectedText` text, as
/// Slack's modal lists do (`preferences/027`), and keeps it whether or not the window is key: Slack's selections never
/// turn grey with the window, where a macOS table's do. The list takes keyboard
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
    /// Carries a button's request out.
    let perform: (DeviceListAction) -> Void
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast
    /// Whether the list has keyboard focus.
    @FocusState private var focused: Bool

    /// A list card.
    package init(
        state: DeviceListCardState, selection: Binding<String?>, offersSignOut: Bool, offersSignInCode: Bool, perform: @escaping (DeviceListAction) -> Void
    ) {
        self.state = state
        _selection = selection
        self.offersSignOut = offersSignOut
        self.offersSignInCode = offersSignInCode
        self.perform = perform
    }

    /// A row's height (3.14.13).
    package static let rowHeight = DeviceListMetrics.rowHeight
    /// The tile's side.
    package static let tileSide = DeviceListMetrics.tileSide
    /// The hairlines' leading inset: the text's leading edge.
    package static let separatorInset = DeviceListMetrics.separatorInset

    /// The card, then its buttons.
    package var body: some View {
        VStack(alignment: .leading, spacing: DeviceListMetrics.actionGap) {
            card
            buttons
            if offersSignInCode {
                Button(DeviceListCopy.getSignInCode) { perform(.getSignInCode) }.buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(DeviceListCopy.getSignInCode).padding(.top, DeviceListMetrics.utilityInset)
            }
        }
        .frame(maxWidth: PreferencesRows.measure, alignment: .leading)
    }

    /// The bordered list.
    private var card: some View {
        DeviceListFrame(fill: colour(.cardBackground), border: colour(.hairline)) {
            switch state {
            case .loading:
                skeleton
                separator
                skeleton
            case .failed:
                DeviceListFrame<EmptyView>.refusal {
                    PrefsText(DeviceListCopy.readFailed, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                }
            case .listed(let rows):
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    rowView(row)
                    if index < rows.count - 1 {
                        DeviceListFrame<EmptyView>.separator(
                            colour(.hairline), bySelection: selection == row.id || selection == rows[index + 1].id)
                    }
                }
            }
        }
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

    /// The loading skeleton and rule share the device row's geometry.
    private var skeleton: some View {
        DeviceListFrame<EmptyView>.skeleton(colour(.skeleton))
    }

    /// The hairline between the loading rows.
    private var separator: some View {
        DeviceListFrame<EmptyView>.separator(colour(.hairline))
    }

    /// One device.
    private func rowView(_ row: DeviceRowContent) -> some View {
        let selected = selection == row.id
        return DeviceRowLabel(row, onSelection: selected)
        .prefsCardRow(chosen: selected, variant: .securityDevice)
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
    package static let selectionInset = SettingsRowPlate.Variant.securityInset
    /// The selection's corner radius.
    package static let selectionRadius = SettingsRowPlate.Variant.securityDevice.radius
    /// The device glyph's size (3.14.13).
    package static let glyphSize = DeviceListMetrics.glyphSize
    /// The seal's size (3.14.5).
    package static let sealSize = DeviceListMetrics.sealSize
    /// The name's size.
    package static let nameSize = DeviceListMetrics.nameSize
    /// The detail's size.
    package static let detailSize = DeviceListMetrics.detailSize

    /// Rename… and Sign Out… for the selection, or Try Again after a failed read.
    @ViewBuilder private var buttons: some View {
        switch state {
        case .failed:
            Button(DeviceListCopy.tryAgain) { perform(.retry) }.buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(DeviceListCopy.tryAgain)
        case .loading:
            EmptyView()
        case .listed(let rows):
            if let selected = rows.first(where: { $0.id == selection }) {
                HStack(spacing: DeviceListMetrics.actionGap) {
                    Button(DeviceListCopy.rename) { perform(.rename(selected.id)) }.buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(DeviceListCopy.rename)
                    if offersSignOut, !selected.isCurrent {
                        Button(DeviceListCopy.signOut) { perform(.signOut(selected.id)) }.buttonStyle(PrefsButtonStyle()).firstClick(.others).fixedSize().accessibilityLabel(DeviceListCopy.signOut)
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

/// A device's 32 pt tile with its glyph, its name in 14 pt Semibold over its detail in 13 pt `metaText`, and the 13 pt
/// seal in `securityMark` trailing for a device its owner cross-signed (3.14.13): the anatomy both devices lists draw,
/// Settings › Devices (`SessionsView`) and `DeviceListCard`. On a selection's `prefsNavSelected` fill the text and the
/// seal take `prefsNavSelectedText`.
struct DeviceRowLabel: View {
    /// The row.
    let row: DeviceRowContent
    /// Whether the row sits on the selection's fill.
    let onSelection: Bool
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The label of `row`.
    init(_ row: DeviceRowContent, onSelection: Bool = false) {
        self.row = row
        self.onSelection = onSelection
    }

    /// The tile, the two lines and the seal, 12 pt apart.
    var body: some View {
        let nameColour: ColourRole = onSelection ? .prefsNavSelectedText : .bodyText
        let text = colour(nameColour)
        let use = SymbolUse(row.glyph.symbolName, DeviceListCard.glyphSize, rendering: .hierarchical)
        let glyph = FabricSymbol.image(use, hierarchicalColour: FabricColor.color(.fixed(nameColour), contrast: contrast))
        let seal = row.isVerified ? FabricSymbol.image(SymbolUse(.checkmarkSealFill, DeviceListCard.sealSize)) : nil
        return SecurityDeviceLabel(
            name: row.name, detail: row.detail, glyph: glyph, seal: seal, verifiedHelp: DeviceListCopy.verifiedHelp,
            nameFont: Font(FabricFont.font(size: DeviceListCard.nameSize, weight: .semibold, design: .standard)),
            detailFont: Font(FabricFont.font(size: DeviceListCard.detailSize, weight: .regular, design: .standard)),
            ink: .init(
                name: text,
                detail: onSelection ? SecurityDeviceLabel.selectedDetail(text) : colour(.metaText),
                tile: onSelection ? SecurityDeviceLabel.selectedTile(text) : colour(.glyphTileFill),
                seal: onSelection ? text : colour(.securityMark)))
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}
