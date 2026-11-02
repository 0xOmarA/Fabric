package import AppKit
internal import FabricPresentation
internal import SwiftUI

/// The gallery's cells, built from the production components with 5.2's fictional cast only (principle 19): Noor
/// Haddad signed in on `example.org`, Ava Chen, Ben Ortiz, Maya Lindqvist, Priya Nair, Sam Taylor and Élodie Laurent.
@MainActor
package enum GallerySamples {
    /// The people the gallery draws, with their Matrix IDs.
    package static let cast: [GalleryPerson] = [
        GalleryPerson(id: "@ava:example.org", name: "Ava Chen"), GalleryPerson(id: "@ben:example.org", name: "Ben Ortiz"),
        GalleryPerson(id: "@noor:example.org", name: "Noor Haddad"), GalleryPerson(id: "@maya:example.org", name: "Maya Lindqvist"),
        GalleryPerson(id: "@priya:example.org", name: "Priya Nair"), GalleryPerson(id: "@sam:example.org", name: "Sam Taylor"),
        GalleryPerson(id: "@élodie:example.net", name: "Élodie Laurent"), GalleryPerson(id: "@release:example.org", name: "Release Bot"),
    ]

    /// A person's monogram content from the cast.
    package static func person(_ index: Int) -> AvatarContent {
        let member = cast[index % cast.count]
        return .personMonogram(userID: member.id, name: member.name)
    }

    /// C28's sizes.
    package static let avatarSides: [CGFloat] = [14, 16, 18, 20, 24, 28, 32, 36, 40, 72, 96]

    /// The avatar sheet's states.
    package static var avatarStates: [String] {
        avatarSides.map { "size-\(Int($0))" } + MonogramPalette.hues.indices.map { "hue-\($0)" }
            + ["room-letter", "emoji", "fallback-figure"] + PresenceMark.allCases.flatMap { mark in GalleryBackground.allCases.map { "presence-\(mark)-\($0)" } }
            + ["badge-seal", "badge-space", "rtl-presence", "rtl-badge"]
    }

    /// One hue's sample ID per index, found by C28's rule over the cast's room IDs.
    package static func id(forHue hue: Int) -> String {
        for number in 0..<512 {
            let id = "!room\(number):example.org"
            if MonogramHue.index(for: id) == hue {
                return id
            }
        }
        return "!design:example.org"
    }

    /// The avatar cells.
    package static func avatarCells() -> [GalleryCell] {
        var cells: [GalleryCell] = []
        for (index, side) in avatarSides.enumerated() {
            cells.append(cell("size-\(Int(side))", avatar(side: side, content: person(index), on: .card), .card))
        }
        for hue in MonogramPalette.hues.indices {
            cells.append(cell("hue-\(hue)", avatar(side: 36, content: .roomMonogram(roomID: id(forHue: hue), name: "Design Review"), on: .card), .card))
        }
        cells.append(cell("room-letter", avatar(side: 36, content: .roomMonogram(roomID: "!design:example.org", name: "design-review"), on: .card), .card))
        cells.append(cell("emoji", avatar(side: 36, content: .personMonogram(userID: "@sam:example.org", name: "🌿 Sam"), on: .card), .card))
        cells.append(cell("fallback-figure", avatar(side: 36, content: .personMonogram(userID: "@x:example.org", name: "…"), on: .card), .card))
        for mark in PresenceMark.allCases {
            for background in GalleryBackground.allCases {
                let view = avatar(side: 36, content: person(0), on: background)
                view.mark = .presence(mark)
                cells.append(cell("presence-\(mark)-\(background)", view, background))
            }
        }
        let seal = avatar(side: 36, content: .roomMonogram(roomID: "!notices:example.org", name: "Server notices"), on: .card)
        seal.mark = .badge(.seal)
        cells.append(cell("badge-seal", seal, .card))
        let space = avatar(side: 36, content: .roomMonogram(roomID: "!design:example.org", name: "design-review"), on: .card)
        space.mark = .badge(.avatar(.roomMonogram(roomID: "!climbing:example.org", name: "Climbing Club")))
        cells.append(cell("badge-space", space, .card))
        let rtlPresence = avatar(side: 36, content: person(1), on: .card)
        rtlPresence.userInterfaceLayoutDirection = .rightToLeft
        rtlPresence.mark = .presence(.online)
        cells.append(cell("rtl-presence", rtlPresence, .card))
        let rtlBadge = avatar(side: 36, content: person(2), on: .card)
        rtlBadge.userInterfaceLayoutDirection = .rightToLeft
        rtlBadge.mark = .badge(.seal)
        cells.append(cell("rtl-badge", rtlBadge, .card))
        return cells
    }

    /// The avatar group sheet's states.
    package static let avatarGroupStates = ["stack-36", "stack-24", "count-tile-3", "count-tile-12", "facepile-1", "facepile-3", "facepile-5"]

    /// The avatar group cells.
    package static func avatarGroupCells() -> [GalleryCell] {
        [
            cell("stack-36", MemberStackView(side: 36, surface: .card, first: person(0), second: person(1)), .card),
            cell("stack-24", MemberStackView(side: 24, surface: .card, first: person(3), second: person(4)), .card),
            cell("count-tile-3", CountTileView(count: 3), .listPane),
            cell("count-tile-12", CountTileView(count: 12), .listPane),
            cell("facepile-1", FacepileView(members: [person(0)]), .card),
            cell("facepile-3", FacepileView(members: (0..<3).map(person)), .card),
            cell("facepile-5", FacepileView(members: (0..<5).map(person)), .card),
        ]
    }

    /// The mark sheet's states.
    package static var markStates: [String] {
        ["pill-1", "pill-12", "pill-99+", "mention-3", "selected-pill-4", "rail-badge-7", "icon-only-mention"]
            + DotKind.allCases.map { "dot-\($0)" } + ["typing", "typing-reduce-motion", "hollow-increase-contrast", "selected-inactive-pill"]
    }

    /// The mark cells.
    package static func markCells(options: DisplayOptions) -> [GalleryCell] {
        var cells: [GalleryCell] = [
            cell("pill-1", CountPillView(style: .list, count: 1), .listPane),
            cell("pill-12", CountPillView(style: .list, count: 12), .listPane),
            cell("pill-99+", CountPillView(style: .list, count: 140), .listPane),
            cell("mention-3", CountPillView(style: .list, count: 3, isMention: true), .listPane),
            cell("selected-pill-4", CountPillView(style: .listSelected, count: 4), .listSelected),
            cell("rail-badge-7", CountPillView(style: .rail, count: 7), .field),
            cell("icon-only-mention", CountPillView(style: .iconOnly, count: 1, isMention: true), .listPane),
        ]
        for kind in DotKind.allCases {
            let background: GalleryBackground = switch kind {
            case .rail: .field
            case .tab: .card
            case .onSelected: .listSelected
            case .unread, .hollow, .invitation: .listPane
            }
            cells.append(cell("dot-\(kind)", UnreadDotView(kind: kind, contrast: options.contrast), background))
        }
        cells.append(cell("typing", TypingDotsView(motion: .standard), .listPane))
        cells.append(cell("typing-reduce-motion", TypingDotsView(motion: .reduced), .listPane))
        cells.append(cell("hollow-increase-contrast", UnreadDotView(kind: .hollow, contrast: .increased), .listPane))
        cells.append(cell("selected-inactive-pill", CountPillView(style: .listSelectedInactive, count: 4), .listSelectedInactive))
        return cells
    }

    /// The field sheet's states.
    package static let fieldStates = [
        "field-floating", "field-edge-to-edge", "field-reduce-transparency", "field-inactive", "field-right-to-left", "card-floating",
        "card-edge-to-edge-trailing", "card-edge-to-edge-middle", "card-full-screen", "card-increase-contrast", "list-wash",
    ]

    /// The field cells: a 300 x 190 field with a wash and a card on it, in each state.
    package static func fieldCells(options: DisplayOptions) -> [GalleryCell] {
        func field(_ name: String, transparency: TransparencySetting = options.transparency, key: WindowKeyState = .key, direction: FieldDirection = .leftToRight, card: CardPlacement = CardPlacement(), contrast: ContrastSetting = options.contrast) -> GalleryCell {
            let source = DisplayOptionsSource.fixed(DisplayOptions(transparency: transparency, contrast: contrast, motion: options.motion, differentiation: options.differentiation))
            let state = FieldState(options: source, keyState: key, direction: direction)
            let fieldView = FieldView(state: state, frame: CGRect(x: 0, y: 0, width: 300, height: 190))
            let edgeToEdge = card.layout == .edgeToEdge
            let wash = ListWashView(state: state, field: fieldView, frame: edgeToEdge ? CGRect(x: 16, y: 20, width: 84, height: 170) : CGRect(x: 16, y: 20, width: 80, height: 164))
            wash.corners = edgeToEdge ? .edgeToEdge : .floating
            fieldView.addSubview(wash)
            let cardFrame = edgeToEdge ? CGRect(x: 100, y: 20, width: card.isTrailingPane ? 200 : 150, height: 170) : CGRect(x: 104, y: 20, width: 188, height: 164)
            let cardView = FloatingCardView(options: source, frame: cardFrame)
            cardView.placement = card
            fieldView.addSubview(cardView)
            return cell(name, fieldView, .card)
        }
        return [
            field("field-floating"), field("field-edge-to-edge", card: CardPlacement(layout: .edgeToEdge)),
            field("field-reduce-transparency", transparency: .reduced), field("field-inactive", key: .notKey),
            field("field-right-to-left", direction: .rightToLeft), field("card-floating"),
            field("card-edge-to-edge-trailing", card: CardPlacement(layout: .edgeToEdge, isTrailingPane: true)),
            field("card-edge-to-edge-middle", card: CardPlacement(layout: .edgeToEdge, isTrailingPane: false)),
            field("card-full-screen", card: CardPlacement(layout: .fullScreen)), field("card-increase-contrast", contrast: .increased),
            field("list-wash"),
        ]
    }

    /// The banner sheet's states.
    package static var bannerStates: [String] {
        BannerKind.allCases.flatMap { ["\($0)", "\($0)-close", "\($0)-narrow"] }
    }

    /// The banner cells, in the fictional words of a session that ended and a server announcement.
    package static func bannerCells(appearance: DesignAppearance, options: DisplayOptions) -> [GalleryCell] {
        var cells: [GalleryCell] = []
        for kind in BannerKind.allCases {
            let text = kind == .warning
                ? BannerText(title: "Your session ended", body: "Your messages and keys stay on this Mac.")
                : BannerText(title: "Maintenance tonight", body: "example.org is updating its server.", quote: "example.org says: Back by 23:00 UTC.")
            for variant in ["", "-close", "-narrow"] {
                let banner = BannerCardView(
                    kind: kind, text: text, actions: [StateAction(title: kind == .warning ? "Sign In Again" : "Learn More") {}],
                    close: variant == "-close" ? StateAction(title: "Close") {} : nil, contrast: options.contrast, appearance: appearance)
                let width: CGFloat = variant == "-narrow" ? 420 : 620
                banner.setFrameSize(NSSize(width: width, height: banner.height(forWidth: width)))
                cells.append(cell("\(kind)\(variant)", banner, .card))
            }
        }
        return cells
    }

    /// The state sheet's states.
    package static let stateStates = [
        "card-no-conversation", "card-no-results", "card-one-sentence", "card-with-buttons", "list-short", "list-empty-account",
        "list-no-mentions", "list-locked", "full-locked", "full-store", "skeleton-card", "skeleton-list", "skeleton-rail",
    ]

    /// The state cells.
    package static func stateCells(appearance: DesignAppearance) -> [GalleryCell] {
        func sized(_ view: NSView, _ size: CGSize) -> NSView {
            view.setFrameSize(size)
            view.layoutSubtreeIfNeeded()
            return view
        }
        let card = CGSize(width: 420, height: 180), list = CGSize(width: 260, height: 220)
        return [
            cell("card-no-conversation", sized(TextStateView(title: "No Conversation Selected", body: nil, appearance: appearance), card), .card),
            cell("card-no-results", sized(TextStateView(title: "No Results", body: "Check the spelling or try a new search.", appearance: appearance), card), .card),
            cell("card-one-sentence", sized(TextStateView(title: nil, body: "Sign in to change these settings.", appearance: appearance), card), .card),
            cell("card-with-buttons", sized(TextStateView(title: "No Threads", body: "Replies in threads show here.", actions: [StateAction(title: "Close") {}], appearance: appearance), card), .card),
            cell("list-short", sized(ListStateView(line: "No Unread Conversations", appearance: appearance), list), .listPane),
            cell("list-empty-account", sized(ListStateView(symbol: .bubbleLeftAndBubbleRight, title: "No Conversations", body: "Start one, or find a room to join.", actions: [StateAction(title: "New Message") {}, StateAction(title: "Browse Public Rooms") {}], appearance: appearance), list), .listPane),
            cell("list-no-mentions", sized(ListStateView(symbol: .at, title: "No Mentions", body: "Messages that mention you appear here.", appearance: appearance), list), .listPane),
            cell("list-locked", sized(ListStateView(symbol: .personCropCircleBadgeExclamationmark, title: "Account Locked", body: "Ask your server's administrator to unlock it.", appearance: appearance), list), .listPane),
            cell("full-locked", sized(FullPageStateView(kind: .lockedAccount, headline: "Your account is locked", sentence: "Ask the administrator of example.org to unlock it.", primary: StateAction(title: "Sign In Again") {}, secondary: StateAction(title: "Sign Out") {}, appearance: appearance), CGSize(width: 560, height: 320)), .card),
            cell("full-store", sized(FullPageStateView(kind: .storeUnavailable, headline: "Fabric can't open its storage", sentence: "Free some space on this Mac, then try again.", primary: StateAction(title: "Try Again") {}, secondary: nil, appearance: appearance), CGSize(width: 560, height: 320)), .card),
            cell("skeleton-card", SkeletonView(shapes: SkeletonView.rows(count: 3, block: 36, width: 300), surface: .card, label: "Loading", frame: CGRect(x: 0, y: 0, width: 300, height: 170)), .card),
            cell("skeleton-list", SkeletonView(shapes: SkeletonView.rows(count: 4, block: 20, width: 240, leading: 16), surface: .listPane, label: "Loading", frame: CGRect(x: 0, y: 0, width: 240, height: 160)), .listPane),
            cell("skeleton-rail", SkeletonView(shapes: (0..<3).map { .block(origin: CGPoint(x: 0, y: CGFloat($0) * 48), side: 36) }, surface: .field, label: "Loading", frame: CGRect(x: 0, y: 0, width: 36, height: 132)), .field),
        ]
    }

    /// The local notice cells.
    package static func noticeCells(appearance: DesignAppearance, options: DisplayOptions) -> [GalleryCell] {
        LocalNoticeKind.allCases.map { kind in
            let band = kind == .identityChange
                ? LocalNoticeBandView(
                    kind: kind, visibilityLabel: "Only visible to you", sentence: "Ava Chen's identity changed",
                    detail: "Messages from Ava Chen may not be from her.", actions: [StateAction(title: "Not Now") {}, StateAction(title: "Verify Ava…") {}],
                    contrast: options.contrast, appearance: appearance)
                : LocalNoticeBandView(
                    kind: kind, visibilityLabel: "Only visible to you", sentence: "Ben Ortiz wants to verify with you", detail: nil,
                    actions: [StateAction(title: "Ignore") {}, StateAction(title: "Verify…") {}], contrast: options.contrast, appearance: appearance)
            band.setFrameSize(NSSize(width: 620, height: 120))
            band.layoutSubtreeIfNeeded()
            band.setFrameSize(NSSize(width: 620, height: band.contentHeight))
            return cell("\(kind)", band, .card)
        }
    }

    /// The sheet sheet's states.
    package static var sheetStates: [String] {
        ContentButtonStyle.allCases.map { "button-\($0)" } + ["header", "header-body", "tabs", "tabs-not-key", "content-card"]
    }

    /// The sheet cells.
    package static func sheetCells(appearance: DesignAppearance, options: DisplayOptions) -> [GalleryCell] {
        var cells: [GalleryCell] = ContentButtonStyle.allCases.map { style in
            let button = style == .plain ? ContentButton(symbol: SymbolUse(.xmark, 12.5, .semibold), label: "Close") : ContentButton(title: style == .destructive ? "Remove" : "Try Again", style: style)
            button.contrast = options.contrast
            return cell("button-\(style)", button, .card)
        }
        for (name, body) in [("header", nil), ("header-body", "Rooms people can find in the directory.")] as [(String, String?)] {
            let header = SheetHeaderView(title: "Create a Room", body: body, closeLabel: "Close", appearance: appearance)
            header.setFrameSize(NSSize(width: 520, height: 120))
            header.layout()
            header.setFrameSize(NSSize(width: 520, height: header.contentHeight + 8))
            cells.append(cell(name, header, .card))
        }
        let tabs = SheetTabsView(titles: ["About", "Members", "Settings"], selected: 1)
        tabs.layoutSubtreeIfNeeded()
        cells.append(cell("tabs", tabs, .card))
        let notKey = SheetTabsView(titles: ["About", "Members", "Settings"], selected: 1)
        notKey.keyState = .notKey
        notKey.layoutSubtreeIfNeeded()
        cells.append(cell("tabs-not-key", notKey, .card))
        let card = ContentCardView(
            rows: [
                .labelValue(label: "Topic", value: "Weekly design review", edit: "Edit"), .staticValue(title: "Local time", value: "4:12 PM"),
                .action(title: "Leave Conversation…", isDestructive: true),
            ], width: 420, appearance: appearance)
        card.layoutSubtreeIfNeeded()
        cells.append(cell("content-card", card, .card))
        return cells
    }

    /// The Preferences rows sheet's states.
    package static let preferencesStates = ["section", "checkbox", "checkbox-dependent", "pop-up", "value", "status-line", "list-card-empty", "list-card", "quiet-link", "key-cap"]

    /// The Preferences rows, hosted.
    package static func preferencesCells() -> [GalleryCell] {
        func hosted<V: View>(_ name: String, _ view: V) -> GalleryCell {
            let host = NSHostingView(rootView: view.padding(8).frame(width: PreferencesRows.measure, alignment: .leading))
            host.setFrameSize(host.fittingSize)
            return cell(name, host, .card)
        }
        return [
            hosted("section", PrefsSection("Notifications", description: "Choose what Fabric tells you about.") { PrefsValueRow("Account", value: "@noor:example.org") }),
            hosted("checkbox", PrefsCheckboxRow("Show a preview of the message", help: "Shown in banners and Notification Center.", isOn: .constant(true))),
            hosted("checkbox-dependent", PrefsCheckboxRow("Include the sender's name", isOn: .constant(false), dependsOnParent: true, parentIsOn: false)),
            hosted("pop-up", PrefsPopUpRow("Text size", items: ["Small", "Default", "Large"], selection: .constant(1), help: "Applies to messages and the composer.")),
            hosted("value", PrefsValueRow("Homeserver", value: "example.org")),
            hosted("status-line", PrefsStatusLine("Key backup is on.", button: PrefsButton("Manage…") {})),
            hosted("list-card-empty", PrefsListCard(rows: [], empty: "You haven't blocked anyone.") { Text($0) }),
            hosted("list-card", PrefsListCard(rows: ["Mallory Quinn", "Sam Taylor"], empty: "") { PrefsText($0, role: .prefsBody, colour: .fixed(.bodyText)) }),
            hosted("quiet-link", PrefsQuietLink("Edit") {}),
            hosted("key-cap", HStack { PrefsText("Press", role: .prefsHelp, colour: .fixed(.metaText)); PrefsKeyCap("⌘K") }),
        ]
    }

    /// The toast sheet's states.
    package static var toastStates: [String] {
        ["link-copied", "code-copied", "forwarded"].flatMap { [$0, "\($0)-opaque"] }
    }

    /// The toast cells, glass and opaque.
    package static func toastCells(appearance: DesignAppearance) -> [GalleryCell] {
        let toasts: [(String, Toast, String)] = [
            ("link-copied", .linkCopied, "Link copied"), ("code-copied", .codeCopied, "Copied"),
            ("forwarded", .forwarded(destination: "design-review"), "Forwarded to design-review"),
        ]
        return toasts.flatMap { name, toast, text in
            [
                cell(name, ToastView(toast, text: text, transparency: .standard, appearance: appearance), .card),
                cell("\(name)-opaque", ToastView(toast, text: text, transparency: .reduced, appearance: appearance), .card),
            ]
        }
    }

    /// The inline error line cells.
    package static func inlineErrorCells(appearance: DesignAppearance) -> [GalleryCell] {
        func line(_ name: String, retry: Bool, width: CGFloat) -> GalleryCell {
            let view = InlineErrorLineView(sentence: "Fabric couldn't load the members.", retry: retry ? StateAction(title: "Try Again") {} : nil, appearance: appearance)
            view.setFrameSize(NSSize(width: width, height: 60))
            view.layoutSubtreeIfNeeded()
            view.setFrameSize(NSSize(width: width, height: view.contentHeight))
            return cell(name, view, .card)
        }
        return [line("alone", retry: false, width: 360), line("retry-beside", retry: true, width: 420), line("retry-under", retry: true, width: 240)]
    }

    /// Every text role, in its colour, on the surface it sits on.
    package static func typographyCells(appearance: DesignAppearance) -> [GalleryCell] {
        TextRole.allCases.map { role in
            let label = NSTextField(labelWithString: role.rawValue)
            var attributes = FabricFont.attributes(role)
            let background: GalleryBackground
            switch role.colour {
            case .role(.theme(let themed)):
                background = themed.rawValue.hasPrefix("rail") || themed.rawValue.hasPrefix("account") ? .field : (themed == .listSelectedText ? .listSelected : .listPane)
                attributes[.foregroundColor] = FabricColor.resolved(themed, in: appearance).color
            case .role(.fixed(let fixed)):
                background = fixed == .monogramText ? .field : .card
                attributes[.foregroundColor] = FabricColor.resolved(fixed, in: appearance).color
            case .glass, .system, .inherent:
                background = .card
                attributes[.foregroundColor] = FabricColor.resolved(.bodyText, in: appearance).color
            }
            label.attributedStringValue = NSAttributedString(string: role.rawValue, attributes: attributes)
            label.sizeToFit()
            return cell(role.rawValue, label, background)
        }
    }

    /// Every colour role as a 64 x 28 swatch over its surface.
    package static func colourCells(appearance: DesignAppearance) -> [GalleryCell] {
        let fixed = ColourRole.allCases.map { role in
            cell(role.rawValue, Swatch(colour: FabricColor.resolved(role, in: appearance)), .card)
        }
        let themed = ThemeColourRole.allCases.map { role in
            cell(role.rawValue, Swatch(colour: FabricColor.resolved(role, in: appearance)), role.rawValue.hasPrefix("list") ? .listPane : (role == .tabUnderline || role.rawValue.hasPrefix("jump") ? .card : .field))
        }
        return fixed + themed
    }

    /// Every symbol of 2.8 at 17 pt in `bodyText`.
    package static func symbolCells(appearance: DesignAppearance) -> [GalleryCell] {
        SymbolName.allCases.map { name in
            let view = NSImageView(image: FabricSymbol.image(SymbolUse(name, 17)) ?? NSImage())
            view.contentTintColor = FabricColor.resolved(.bodyText, in: appearance).color
            view.setFrameSize(NSSize(width: 28, height: 28))
            return cell(name.rawValue, view, .card)
        }
    }

    /// An avatar of `side` showing `content` on `background`'s surface.
    private static func avatar(side: CGFloat, content: AvatarContent, on background: GalleryBackground) -> AvatarView {
        let view = AvatarView(side: side, surface: background.avatarSurface)
        view.show(content)
        return view
    }

    /// A cell.
    private static func cell(_ state: String, _ view: NSView, _ background: GalleryBackground) -> GalleryCell {
        GalleryCell(state: state, view: view, background: background)
    }
}

/// One person of 5.2's cast.
nonisolated package struct GalleryPerson: Sendable, Hashable {
    /// The Matrix user ID.
    package let id: String
    /// The display name.
    package let name: String
}

/// A colour swatch: a rounded rectangle filled with one resolved value inside a mid-grey outline, so a value equal to
/// the surface or a role that draws nothing in an appearance still shows where it is.
@MainActor
private final class Swatch: NSView {
    /// The colour.
    let colour: SRGBValue

    /// A swatch of `colour`.
    init(colour: SRGBValue) {
        self.colour = colour
        super.init(frame: CGRect(x: 0, y: 0, width: 64, height: 28))
        wantsLayer = true
        layer?.backgroundColor = colour.color.cgColor
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.borderColor = SRGBValue(hex: 0x808080).color.cgColor
    }

    /// Swatches are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }
}
