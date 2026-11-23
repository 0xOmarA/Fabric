import AppKit
import FabricComponents

/// The first twenty of the components the coverage list held as pending (the lead's order of 2026-11-23 06:41: chips,
/// rows, capsules, badges and the rail's initials first), each built showing the sample in a given ink, so the check
/// draws a clear-ink twin for those that resolve their colours themselves.
extension Specimen {
    /// Every specimen of the first batch.
    static var batchOne: [Specimen] {
        [chip, token, capsule, countTile, privacyBadge, linkButton, statusPlate, navigationCell, suggestionRow, callMenuRow, railInitials]
    }

    /// A specimen built twice, in `ink` and in clear.
    static func twin(_ name: String, _ size: CGSize, make: @escaping @MainActor @Sendable (NSColor) -> NSView) -> Specimen {
        Specimen(name: name, size: size, make: { make(.labelColor) }, makeHidden: { make(.clear) })
    }

    /// The search suggestions' palette with its words in `ink`.
    @MainActor static func suggestionPalette(_ ink: NSColor) -> SearchSuggestionPalette {
        SearchSuggestionPalette(body: ink, name: ink, meta: ink, link: ink, edge: .separatorColor, tile: .quaternaryLabelColor, selection: .selectedContentBackgroundColor, selectedInk: ink)
    }

    /// A search suggestion chip (From me, Has a link).
    static var chip: Specimen {
        twin("suggestion-chip", CGSize(width: 120, height: 28)) { ink in
            SearchSuggestionChip(0, title: CenteredTextProbe.sample, image: nil, font: CenteredTextProbe.lato(13, .semibold), symbolOnly: false) {
                suggestionPalette(ink)
            }
        }
    }

    /// A recipient chip in New Message and the people forms.
    static var token: Specimen {
        twin("recipient-token", CGSize(width: 124, height: PeopleTokenLayout.height)) { ink in
            RecipientTokenView(
                title: CenteredTextProbe.sample, spokenName: "", help: nil, font: CenteredTextProbe.lato(18), ink: ink, leading: nil, flushLeading: false,
                removeImage: nil, removeLabel: "Remove") { (.systemBlue, nil) }
        }
    }

    /// The sidebar's unread mentions capsule.
    static var capsule: Specimen {
        twin("unread-mentions-capsule", CGSize(width: 150, height: 28)) { ink in
            let capsule = UnreadMentionsCapsule(
                caption: CenteredTextProbe.sample, font: CenteredTextProbe.lato(12, .semibold), height: 28, button: NSButton(),
                symbol: { _ in nil }, spoken: { _ in "" }, palette: { _, _ in (fill: .systemBlue, ink: ink) })
            capsule.show(.below)
            return capsule
        }
    }

    /// A group picture's count tile ("+8").
    static var countTile: Specimen {
        twin("avatar-count-tile", CGSize(width: 20, height: 20)) { ink in
            AvatarCountTile(count: 8, side: 20, font: CenteredTextProbe.lato(11, .semibold)) { _ in
                AvatarCountTile.Palette(fill: .controlBackgroundColor, edge: .separatorColor, ink: ink)
            }
        }
    }

    /// The conversation header's privacy badge ("Not encrypted").
    static var privacyBadge: Specimen {
        twin("header-privacy-badge", CGSize(width: 80, height: 20)) { ink in
            HeaderPrivacyBadge(title: CenteredTextProbe.sample, hint: "", font: CenteredTextProbe.lato(11.5, .semibold), image: nil) { _ in
                HeaderBadgeMaterial(fill: .quaternaryLabelColor, ink: ink, edge: nil, line: 1)
            }
        }
    }

    /// A search results' link button ("Most recent").
    static var linkButton: Specimen {
        twin("search-result-link-button", CGSize(width: 60, height: 17)) { ink in
            let button = SearchResultLinkButton(
                metrics: .init(height: 17, disclosureGap: 5, disclosureWidth: 9), font: { CenteredTextProbe.lato($0, .semibold) }, ink: { _ in ink },
                marker: { _ in nil })
            button.show(CenteredTextProbe.sample, size: 12.5, chevron: false)
            return button
        }
    }

    /// A status footer's plate button ("3 more…").
    static var statusPlate: Specimen {
        Specimen(name: "status-plate-button", size: CGSize(width: 80, height: 24)) {
            let button = StatusPlateButton(icon: nil, hover: { _ in .systemGray })
            button.attributedTitle = NSAttributedString(string: CenteredTextProbe.sample, attributes: [.font: CenteredTextProbe.lato(13)])
            return button
        }
    }

    /// A Settings navigation row's title.
    static var navigationCell: Specimen {
        twin("settings-navigation-cell", CGSize(width: 221, height: 32)) { ink in
            AppKitSettingsNavigationCell(.pane(CenteredTextProbe.sample, symbol: nil, badge: nil), attributes: { _, _, _ in
                [.font: CenteredTextProbe.lato(13), .foregroundColor: ink]
            }, tileColour: { _ in .clear })
        }
    }

    /// A search suggestion row (a recent search).
    static var suggestionRow: Specimen {
        twin("search-suggestion-row", CGSize(width: 560, height: 32)) { ink in
            let font = CenteredTextProbe.lato(15)
            let row = SearchSuggestionRow(
                message: false, portrait: NSView(), removeImage: nil, removeTitle: "Remove", titleFont: font, subtitleFont: font, timeFont: font,
                bodyFont: font) { suggestionPalette(ink) }
            row.show(
                title: NSAttributedString(string: CenteredTextProbe.sample, attributes: [.font: font]), subtitle: "", timestamp: "", excerpt: NSAttributedString(),
                symbol: nil, tiled: false, showsPortrait: false, inlineSubtitle: false, removable: false, accessibilityKind: "Recent search",
                accessibilityTitle: CenteredTextProbe.sample)
            return row
        }
    }

    /// A call's device menu status row.
    static var callMenuRow: Specimen {
        Specimen(name: "call-menu-status-row", size: CGSize(width: 200, height: 22)) {
            CallMenuStatusRow.item(CenteredTextProbe.sample).view ?? NSView()
        }
    }

    /// A rail space tile's initials.
    static var railInitials: Specimen {
        twin("rail-space-initials", CGSize(width: 32, height: 32)) { ink in
            let button = RailProbeButton(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
            button.isBordered = false
            button.title = ""
            button.imagePosition = .imageOnly
            let plate = ActionButtonView.RailTileDecoration(
                button: button, kind: .space, measure: .init(radius: 8, selectedRadius: 10, selectedOutset: 2, ringWidth: 2, ringRadius: 12),
                font: CenteredTextProbe.lato(14, .heavy))
            plate.initials.stringValue = "HI"
            plate.paint(.init(), colours: .init(
                glyph: .white, selected: .gray, hover: .gray, account: .lightGray, initials: ink, dot: .red, create: .gray, selectedEdge: nil))
            plate.place(unread: false)
            button.plate = plate
            return button
        }
    }
}

/// A rail tile's native button that keeps its decoration alive, as the rail's tile does.
final class RailProbeButton: ActionButtonView {
    /// The decoration painted around the button.
    var plate: ActionButtonView.RailTileDecoration?
}
