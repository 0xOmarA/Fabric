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
            detail = DeviceRowCopy.thisMac
        } else if let seen = session.lastSeen {
            detail = DeviceRowCopy.lastSeen(seen, now: now, locale: locale)
        } else {
            detail = session.id.rawValue
        }
        if case .oldSessionOfThisMac = session.origin {
            detail += " · " + SessionsCopy.oldSession
        }
    }
}

/// The words of the devices list.
nonisolated package enum DeviceRowCopy {
    /// This Mac's detail line.
    package static let thisMac = "This Mac"
    /// The seal's tooltip.
    package static let verifiedHelp = "Verified"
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

/// The visible tile, name, detail and verification seal used by the Devices tab (DESIGN.md 3.14.13).
struct DeviceRowLabel: View {
    /// The row.
    let row: DeviceRowContent
    /// Whether it is the persistent current choice.
    let selected: Bool
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The label of `row`.
    init(_ row: DeviceRowContent, selected: Bool = false) {
        self.row = row
        self.selected = selected
    }

    /// The label and the applicable seal in the shared device row layout.
    var body: some View {
        let tile = selected ? colour(.prefsNavSelectedText).opacity(DeviceRowMetrics.selectedTileOpacity) : colour(.glyphTileFill)
        let detail = selected ? colour(.prefsNavSelectedText).opacity(DeviceRowMetrics.selectedDetailOpacity) : colour(.metaText)
        return DeviceRowLayout(
            tile: RoundedRectangle(cornerRadius: DeviceRowMetrics.tileRadius, style: .continuous)
                .fill(tile).frame(width: DeviceRowMetrics.tileSide, height: DeviceRowMetrics.tileSide).overlay(glyph),
            name: Text(row.name).font(Font(FabricFont.font(size: DeviceRowMetrics.nameSize, weight: .semibold, design: .standard)))
                .foregroundStyle(colour(textRole)).lineLimit(1).truncationMode(.middle),
            detail: Text(row.detail).font(Font(FabricFont.font(size: DeviceRowMetrics.detailSize, weight: .regular, design: .standard)))
                .foregroundStyle(detail).lineLimit(1),
            seal: row.isVerified ? verificationSeal : nil
        )
    }

    /// The device glyph, drawn in the current body colour.
    private var glyph: some View {
        let ink = FabricColor.color(.fixed(textRole), contrast: contrast)
        let use = SymbolUse(Self.symbolName(row.glyph), DeviceRowMetrics.glyphSize, rendering: .hierarchical)
        return Image(nsImage: FabricSymbol.image(use, hierarchicalColour: ink) ?? NSImage()).accessibilityHidden(true)
    }

    /// The seal is decorative; the row's spoken label already includes verification.
    private var verificationSeal: some View {
        Image(nsImage: FabricSymbol.image(SymbolUse(.checkmarkSealFill, DeviceRowMetrics.sealSize)) ?? NSImage()).renderingMode(.template)
            .foregroundStyle(colour(selected ? .prefsNavSelectedText : .securityMark)).accessibilityHidden(true).help(DeviceRowCopy.verifiedHelp)
    }

    /// Both the selected name and selected glyph use the selected ink.
    private var textRole: ColourRole { selected ? .prefsNavSelectedText : .bodyText }

    /// The symbol of a device kind, shared with the own-device request line.
    static func symbolName(_ kind: DeviceGlyph) -> SymbolName {
        switch kind {
        case .laptop: .laptopcomputer
        case .desktop: .desktopcomputer
        case .phone: .iphone
        }
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}
