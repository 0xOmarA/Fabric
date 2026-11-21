internal import FabricComponents
package import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricRuntime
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

    /// A person's default avatar from the cast.
    package static func person(_ index: Int) -> AvatarContent {
        let member = cast[index % cast.count]
        return (try? UserId(member.id)).map { .defaultAvatar(userID: $0) } ?? .personNotKnown
    }

    /// C28's sizes.
    package static let avatarSides: [CGFloat] = [14, 16, 18, 20, 24, 28, 32, 36, 40, 72, 96]

    /// The avatar sheet's states.
    package static var avatarStates: [String] {
        avatarSides.map { "size-\(Int($0))" } + DefaultAvatarPalette.pairs.indices.map { "pair-\($0)" } + MonogramPalette.hues.indices.map { "hue-\($0)" }
            + ["room-letter", "room-emoji"] + PresenceMark.allCases.flatMap { mark in GalleryBackground.allCases.map { "presence-\(mark)-\($0)" } }
            + ["badge-seal", "badge-space", "rtl-presence", "rtl-badge"]
    }

    /// One default avatar pair's sample user ID per index, found by C28's rule.
    package static func id(forPair pair: Int) -> String {
        for number in 0..<4096 {
            let id = "@person\(number):example.org"
            if MonogramHue.index(for: id, among: DefaultAvatarPalette.pairs.count) == pair {
                return id
            }
        }
        return "@person:example.org"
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

    /// The avatar cells, in the display options' contrast.
    package static func avatarCells(options: DisplayOptions) -> [GalleryCell] {
        func avatar(side: CGFloat, content: AvatarContent, on background: GalleryBackground) -> AvatarView {
            Self.avatar(side: side, content: content, on: background, contrast: options.contrast)
        }
        var cells: [GalleryCell] = []
        for (index, side) in avatarSides.enumerated() {
            cells.append(cell("size-\(Int(side))", avatar(side: side, content: person(index), on: .card), .card))
        }
        for pair in DefaultAvatarPalette.pairs.indices {
            cells.append(cell("pair-\(pair)", avatar(side: 36, content: (try? UserId(id(forPair: pair))).map { .defaultAvatar(userID: $0) } ?? .personNotKnown, on: .card), .card))
        }
        for hue in MonogramPalette.hues.indices {
            cells.append(cell("hue-\(hue)", avatar(side: 36, content: .roomMonogram(roomID: id(forHue: hue), name: "Design Review"), on: .card), .card))
        }
        cells.append(cell("room-letter", avatar(side: 36, content: .roomMonogram(roomID: "!design:example.org", name: "design-review"), on: .card), .card))
        cells.append(cell("room-emoji", avatar(side: 36, content: .roomMonogram(roomID: "!garden:example.org", name: "\u{1F33F} Garden"), on: .card), .card))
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
        let rtlBadge = avatar(side: 36, content: .roomMonogram(roomID: "!notices:example.org", name: "Server notices"), on: .card)
        rtlBadge.userInterfaceLayoutDirection = .rightToLeft
        rtlBadge.mark = .badge(.seal)
        cells.append(cell("rtl-badge", rtlBadge, .card))
        return cells
    }

    /// The avatar group sheet's states.
    package static let avatarGroupStates = ["stack-36", "stack-24", "count-tile-3", "count-tile-12", "facepile-1", "facepile-3", "facepile-5"]

    /// The avatar group cells, in the display options' contrast.
    package static func avatarGroupCells(options: DisplayOptions) -> [GalleryCell] {
        [
            cell("stack-36", MemberStackView(side: 36, surface: .card, first: person(0), second: person(1)), .card),
            cell("stack-24", MemberStackView(side: 24, surface: .card, first: person(3), second: person(4)), .card),
            cell("count-tile-3", CountTileView(count: 3, contrast: options.contrast), .listPane),
            cell("count-tile-12", CountTileView(count: 12, contrast: options.contrast), .listPane),
            cell("facepile-1", FacepileView(members: [person(0)]), .card),
            cell("facepile-3", FacepileView(members: (0..<3).map(person)), .card),
            cell("facepile-5", FacepileView(members: (0..<5).map(person)), .card),
        ]
    }

    /// The mark sheet's states: every mark on the surface it belongs to, every list dot on the plain, selected and
    /// receded selected row, and the list marks again on `listHover` and both selected pills (C29's gallery list), so
    /// the selected-pair rule shows for every list mark: pills, the icon-only `@`, each dot and the typing dots.
    package static var markStates: [String] {
        ["pill-1", "pill-12", "pill-99+", "mention-3", "selected-pill-4", "rail-badge-7", "icon-only-mention"]
            + DotKind.allCases.map { "dot-\($0.name)" } + ["typing", "typing-reduce-motion", "hollow-increase-contrast", "selected-inactive-pill"]
            + ["hover-pill-12", "hover-mention-3", "hover-icon-only-mention"] + ListDot.allCases.map { "hover-dot-\($0)" } + ["hover-typing"]
            + ["selected-mention-3", "selected-icon-only-mention", "selected-typing"]
            + ["selected-inactive-mention-3", "selected-inactive-icon-only-mention", "selected-inactive-typing"]
    }

    /// The mark cells.
    package static func markCells(options: DisplayOptions) -> [GalleryCell] {
        let contrast = options.contrast
        func pill(_ style: CountPillStyle, _ count: Int, mention: Bool = false) -> CountPillView {
            CountPillView(style: style, count: count, isMention: mention, contrast: contrast)
        }
        func typing(_ role: PaintRole = .theme(.listMeta), motion: MotionSetting = .standard) -> TypingDotsView {
            TypingDotsView(role: role, motion: motion, contrast: contrast)
        }
        var cells: [GalleryCell] = [
            cell("pill-1", pill(.list(.unselected), 1), .listPane),
            cell("pill-12", pill(.list(.unselected), 12), .listPane),
            cell("pill-99+", pill(.list(.unselected), 140), .listPane),
            cell("mention-3", pill(.list(.unselected), 3, mention: true), .listPane),
            cell("selected-pill-4", pill(.list(.selected), 4), .listSelected),
            cell("rail-badge-7", pill(.rail, 7), .field),
            cell("icon-only-mention", pill(.iconOnly(.unselected), 1, mention: true), .listPane),
        ]
        for kind in DotKind.allCases {
            let background: GalleryBackground = switch kind {
            case .rail: .field
            case .tab: .card
            case .list(_, .unselected): .listPane
            case .list(_, .selected): .listSelected
            case .list(_, .selectedInactive): .listSelectedInactive
            }
            cells.append(cell("dot-\(kind.name)", UnreadDotView(kind: kind, contrast: contrast), background))
        }
        cells.append(cell("typing", typing(), .listPane))
        cells.append(cell("typing-reduce-motion", typing(motion: .reduced), .listPane))
        cells.append(cell("hollow-increase-contrast", UnreadDotView(kind: .list(.hollow, on: .unselected), contrast: .increased), .listPane))
        cells.append(cell("selected-inactive-pill", pill(.list(.selectedInactive), 4), .listSelectedInactive))
        cells += [
            cell("hover-pill-12", pill(.list(.unselected), 12), .listHover),
            cell("hover-mention-3", pill(.list(.unselected), 3, mention: true), .listHover),
            cell("hover-icon-only-mention", pill(.iconOnly(.unselected), 1, mention: true), .listHover),
        ]
        cells += ListDot.allCases.map { dot in
            cell("hover-dot-\(dot)", UnreadDotView(kind: .list(dot, on: .unselected), contrast: contrast), .listHover)
        }
        cells += [
            cell("hover-typing", typing(), .listHover),
            cell("selected-mention-3", pill(.list(.selected), 3, mention: true), .listSelected),
            cell("selected-icon-only-mention", pill(.iconOnly(.selected), 1, mention: true), .listSelected),
            cell("selected-typing", typing(.theme(.listSelectedText)), .listSelected),
            cell("selected-inactive-mention-3", pill(.list(.selectedInactive), 3, mention: true), .listSelectedInactive),
            cell("selected-inactive-icon-only-mention", pill(.iconOnly(.selectedInactive), 1, mention: true), .listSelectedInactive),
            cell("selected-inactive-typing", typing(.theme(.listSelectedInactiveText)), .listSelectedInactive),
        ]
        return cells
    }

    /// The field sheet's states.
    package static let fieldStates = [
        "field-floating", "field-edge-to-edge", "field-reduce-transparency", "field-inactive", "field-right-to-left", "card-floating",
        "card-edge-to-edge-trailing", "card-edge-to-edge-middle", "card-full-screen", "card-increase-contrast", "list-wash",
    ]

    /// The field cells: a 300 x 190 stand-in window of field with a wash and a card on it, in each state. The window's
    /// 20 pt corners clip it as the renderer clips a window (2.9.11), except in full screen, where the window is square.
    /// Floating, the pane and the card keep 8 pt of field between them and to the trailing and bottom edges; edge to
    /// edge they meet each other and the window's edges, and the middle card is followed by the thread card it meets
    /// with a hairline (2.9.12). Right to left, the rail, the pane and the card mirror with the field's glows (2.9.4).
    package static func fieldCells(options: DisplayOptions) -> [GalleryCell] {
        let size = CGSize(width: 300, height: 190), rail: CGFloat = 16, band: CGFloat = 20, gutter: CGFloat = 8
        func field(
            _ name: String, transparency: TransparencySetting = options.transparency, key: WindowKeyState = .key, direction: FieldDirection = .leftToRight,
            card: CardPlacement = CardPlacement(), contrast: ContrastSetting = options.contrast
        ) -> GalleryCell {
            let source = DisplayOptionsSource.fixed(DisplayOptions(transparency: transparency, contrast: contrast, motion: options.motion, differentiation: options.differentiation))
            let state = FieldState(options: source, keyState: key, direction: direction)
            let fieldView = FieldView(state: state, frame: CGRect(origin: .zero, size: size))
            if card.layout != .fullScreen {
                fieldView.layer?.cornerRadius = FabricMetric[.windowCorner]
                fieldView.layer?.cornerCurve = .continuous
                fieldView.layer?.masksToBounds = true
            }
            let edgeToEdge = card.layout == .edgeToEdge
            let layoutDirection: NSUserInterfaceLayoutDirection = direction == .rightToLeft ? .rightToLeft : .leftToRight
            func placed(_ frame: CGRect) -> CGRect {
                direction == .rightToLeft ? CGRect(x: size.width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height) : frame
            }
            let bottom = edgeToEdge ? size.height : size.height - gutter
            let paneWidth: CGFloat = 80
            let wash = ListWashView(state: state, field: fieldView, frame: placed(CGRect(x: rail, y: band, width: paneWidth, height: bottom - band)))
            wash.corners = edgeToEdge ? .edgeToEdge : .floating
            wash.userInterfaceLayoutDirection = layoutDirection
            fieldView.addSubview(wash)
            let cardLeading = rail + paneWidth + (edgeToEdge ? 0 : gutter)
            let cardTrailing = edgeToEdge ? size.width : size.width - gutter
            let cards: [(CGRect, CardPlacement)]
            if edgeToEdge, !card.isTrailingPane {
                let split = cardLeading + ((cardTrailing - cardLeading) * 0.55).rounded()
                cards = [
                    (CGRect(x: cardLeading, y: band, width: split - cardLeading, height: bottom - band), card),
                    (CGRect(x: split, y: band, width: cardTrailing - split, height: bottom - band), CardPlacement(layout: .edgeToEdge, isTrailingPane: true, follows: .card)),
                ]
            } else {
                cards = [(CGRect(x: cardLeading, y: band, width: cardTrailing - cardLeading, height: bottom - band), card)]
            }
            for (frame, placement) in cards {
                let cardView = FloatingCardView(options: source, frame: placed(frame))
                cardView.userInterfaceLayoutDirection = layoutDirection
                cardView.placement = placement
                fieldView.addSubview(cardView)
            }
            return cell(name, onDesktop(fieldView), .card)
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
        "list-no-mentions", "list-locked", "full-locked", "full-locked-support", "full-store", "skeleton-card", "skeleton-list", "skeleton-rail",
    ]

    /// The state cells; the skeletons in the display options' contrast.
    package static func stateCells(appearance: DesignAppearance, options: DisplayOptions) -> [GalleryCell] {
        func sized(_ view: NSView, _ size: CGSize) -> NSView {
            view.setFrameSize(size)
            view.layoutSubtreeIfNeeded()
            return view
        }
        let card = CGSize(width: 420, height: 180), list = CGSize(width: 260, height: 220), page = CGSize(width: 560, height: 340)
        let damaged = BannerContent(.storage(.unavailable(.corrupt)))
        let damagedActions = damaged.button.map { FullPageActions.primary(StateAction(title: BannerCopy.label(of: $0)) {}) } ?? .none
        return [
            cell("card-no-conversation", sized(TextStateView(title: "No Conversation Selected", body: nil, appearance: appearance), card), .card),
            cell("card-no-results", sized(TextStateView(title: "No Results", body: "Check the spelling or try a new search.", appearance: appearance), card), .card),
            cell("card-one-sentence", sized(TextStateView(title: nil, body: "Sign in to change these settings.", appearance: appearance), card), .card),
            cell("card-with-buttons", sized(TextStateView(title: "No Conversation Selected", body: "Start a conversation, or browse public rooms.", actions: [StateAction(title: "New Message") {}, StateAction(title: "Browse Public Rooms") {}], appearance: appearance), card), .card),
            cell("list-short", sized(ListStateView(line: "No Unread Conversations", appearance: appearance), list), .listPane),
            cell("list-empty-account", sized(ListStateView(symbol: .bubbleLeftAndBubbleRight, title: "No Conversations", body: "Start one, or find a room to join.", actions: [StateAction(title: "New Message") {}, StateAction(title: "Browse Public Rooms") {}], appearance: appearance), list), .listPane),
            cell("list-no-mentions", sized(ListStateView(symbol: .at, title: "No Mentions", body: "Messages that mention you appear here.", appearance: appearance), list), .listPane),
            cell("list-locked", sized(ListStateView(symbol: .personCropCircleBadgeExclamationmark, title: "Account Locked", body: "Ask your server's administrator to unlock it.", appearance: appearance), list), .listPane),
            cell("full-locked", sized(FullPageStateView.lockedAccount(server: "example.org", userID: "@noor:example.org", reason: nil, contactSupport: nil, appearance: appearance), page), .card),
            cell("full-locked-support", sized(FullPageStateView.lockedAccount(server: "example.org", userID: "@noor:example.org", reason: "Too many failed sign-ins.", contactSupport: {}, appearance: appearance), page), .card),
            cell("full-store", sized(FullPageStateView.storeCannotOpen(sentence: BannerCopy.text(of: damaged.banner), actions: damagedActions, appearance: appearance), page), .card),
            cell("skeleton-card", transcriptSkeleton(contrast: options.contrast), .card),
            cell("skeleton-list", SkeletonView(shapes: SkeletonView.listRows(paneWidth: list.width), surface: .listPane, contrast: options.contrast, label: "Loading", frame: CGRect(x: 0, y: 0, width: list.width, height: FabricMetric.listRowPitch(.medium) * 8)), .listPane),
            cell("skeleton-rail", SkeletonView(shapes: SkeletonView.railTiles, surface: .field, contrast: options.contrast, label: "Loading", frame: CGRect(x: 0, y: 0, width: MetricToken.railSpaceTile.numbers[0], height: MetricToken.railSpacePitch.numbers[0] + MetricToken.railSpaceTile.numbers[0])), .field),
        ]
    }

    /// The conversation card's skeleton (3.31.2, `states/077`): four of the transcript's rows, fading toward the bottom,
    /// across the card from the message margin to 20 pt past the longest bar.
    private static func transcriptSkeleton(contrast: ContrastSetting) -> SkeletonView {
        let rows = 4
        let shapes = SkeletonView.transcriptRows(count: rows)
        let width = (shapes.map(\.frame.maxX).max() ?? 0) + FabricMetric[.messageMargin]
        return SkeletonView(
            shapes: shapes, surface: .card, fade: .towardBottom, contrast: contrast, label: "Loading",
            frame: CGRect(x: 0, y: 0, width: width, height: SkeletonView.transcriptHeight(count: rows)))
    }

    /// The local notice cells.
    package static func noticeCells(appearance: DesignAppearance, options: DisplayOptions) -> [GalleryCell] {
        LocalNoticeKind.allCases.map { kind in
            let band = kind == .identityChange
                ? LocalNoticeBandView(
                    notice: .identityChange, sentence: "Ava Chen's identity changed",
                    detail: "This can happen when Ava Chen resets their account or signs in on a new device. Verify Ava Chen again to be sure.",
                    actions: [StateAction(title: "Not Now") {}, StateAction(title: "Verify Ava Chen…") {}], contrast: options.contrast, appearance: appearance)
                : LocalNoticeBandView(
                    notice: .verificationRequest(time: "9:41\u{202F}AM"), sentence: "Ben Ortiz wants to verify.", detail: nil,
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
        let tabs = SheetTabsView(titles: ["About", "Members", "Settings"], selected: 1, contrast: options.contrast)
        tabs.layoutSubtreeIfNeeded()
        cells.append(cell("tabs", tabs, .card))
        let notKey = SheetTabsView(titles: ["About", "Members", "Settings"], selected: 1, contrast: options.contrast)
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

    /// The Preferences rows sheet's states: two sections with the hairline between them, then every row kind of C69.
    package static let preferencesStates = [
        "sections", "checkbox", "checkbox-dependent-off", "checkbox-dependent-on", "radio-group", "pop-up", "field", "field-error", "value",
        "button-row", "slider-and-example", "status-line", "banner", "list-card-empty", "list-card", "quiet-link", "key-cap",
    ]

    /// The Preferences rows, hosted at the measure in the display options' contrast.
    package static func preferencesCells(options: DisplayOptions) -> [GalleryCell] {
        func hosted<V: View>(_ name: String, _ view: V) -> GalleryCell {
            let host = NSHostingView(
                rootView: view.frame(width: PreferencesRows.measure, alignment: .leading).padding(8).environment(\.fabricContrast, options.contrast))
            host.setFrameSize(host.fittingSize)
            return cell(name, host, .card)
        }
        return [
            hosted("sections", twoSections),
            hosted("checkbox", PrefsCheckboxRow("Show a preview of the message", help: "Shown in banners and Notification Center.", isOn: .constant(true))),
            hosted("checkbox-dependent-off", dependentPair(parent: .off)),
            hosted("checkbox-dependent-on", dependentPair(parent: .on)),
            hosted(
                "radio-group",
                PrefsRadioGroup(
                    "Conversation list", options: [PrefsRadioOption("Compact"), PrefsRadioOption("Standard", help: "Shows a preview of the latest message under each name.")],
                    selection: .constant(0))),
            hosted("pop-up", PrefsPopUpRow("Text size", items: ["Small", "Default", "Large"], selection: .constant(1), help: "Applies to messages and the composer.")),
            hosted("field", PrefsFieldRow("Display name", value: .constant("Noor Haddad"), notes: PrefsFieldNotes(help: "Shown to people in your conversations."))),
            hosted("field-error", PrefsFieldRow("Display name", value: .constant(""), notes: PrefsFieldNotes(error: "Enter a display name."))),
            hosted("value", PrefsValueRow("Homeserver", value: "example.org")),
            hosted("button-row", PrefsButtonRow([PrefsButton("Export Keys…") {}, PrefsButton("Import Keys…") {}])),
            hosted("slider-and-example", textSizeRow),
            hosted("status-line", PrefsStatusLine("Key backup is on.", button: PrefsButton("Manage…") {})),
            hosted(
                "banner",
                PrefsSection("Account") {
                    PrefsBannerRow(
                        kind: .warning, text: BannerText(title: "Your session ended", body: "Sign in again to change these settings."),
                        action: StateAction(title: "Sign In Again") {})
                    PrefsValueRow("Account", value: "@noor:example.org")
                }),
            hosted("list-card-empty", PrefsListCard(rows: [], empty: "You haven't blocked anyone.") { Text($0) }),
            hosted(
                "list-card",
                PrefsListCard(
                    rows: ["Ben Ortiz", "Sam Taylor"], empty: "", removal: PrefsRowRemoval(label: { "Unblock \($0)" }, action: { _ in }),
                    add: PrefsButton("Block Someone…") {}
                ) { PrefsText($0, role: .prefsBody, colour: .fixed(.bodyText)) }),
            hosted("quiet-link", PrefsQuietLink("Edit") {}),
            hosted("key-cap", HStack { PrefsText("Press", role: .prefsHelp, colour: .fixed(.metaText)); PrefsKeyCap("⌘K") }),
        ]
    }

    /// Two sections with C69's hairline between them, 24 pt above and below it.
    private static var twoSections: some View {
        VStack(alignment: .leading, spacing: 0) {
            PrefsSection("Notifications", description: "Choose what Fabric tells you about.") {
                PrefsCheckboxRow("Show a preview of the message", isOn: .constant(true))
            }
            PrefsSectionDivider()
            PrefsSection("Privacy") { PrefsValueRow("Account", value: "@noor:example.org") }
        }
    }

    /// 3.24's text size: the section, the select on the middle step and the example card with a stand-in of C40's
    /// message row at that step (5.7: C40 is W14.5's).
    private static var textSizeRow: some View {
        PrefsSection("Text size", description: "Message text in conversations and threads.") {
            PrefsTextSizeRow("Text size", scale: .constant(.standard), itemTitle: { "\(Int($0.bodyPointSize)) pt" })
            PrefsExampleCard("Here's an example:") { ExampleMessageRow(scale: .standard) }
        }
    }

    /// A parent checkbox row with its dependent row under it, the parent `parent`: off, the dependent row is disabled
    /// with its title in the disabled ink; on, it can be changed. Both show the dependent row's 20 pt indent (C69).
    private static func dependentPair(parent: PrefsParentState) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PrefsCheckboxRow("Show a preview of the message", isOn: .constant(parent == .on))
            PrefsCheckboxRow("Include the sender's name", isOn: .constant(parent == .on), placement: .dependent(parent: parent))
        }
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

    /// The inline error line cells, each line at its cell's leading edge: the narrow line that puts Try Again under
    /// its sentence sits at the leading edge of a frame as wide as the widest line, so the three align.
    package static func inlineErrorCells(appearance: DesignAppearance) -> [GalleryCell] {
        let frameWidth: CGFloat = 420
        func line(_ name: String, retry: Bool, width: CGFloat) -> GalleryCell {
            let view = makeInlineRetryNotice(sentence: "Fabric couldn't load the members.", retry: retry ? StateAction(title: "Try Again") {} : nil, appearance: appearance)
            view.setFrameSize(NSSize(width: width, height: 60))
            view.layoutSubtreeIfNeeded()
            view.setFrameSize(NSSize(width: width, height: view.contentHeight))
            let holder = NSView(frame: CGRect(x: 0, y: 0, width: frameWidth, height: view.frame.height))
            holder.addSubview(view)
            return cell(name, holder, .card)
        }
        return [line("alone", retry: false, width: 360), line("retry-beside", retry: true, width: frameWidth), line("retry-under", retry: true, width: 240)]
    }

    /// The typography sheet's states: every text role, then the search field's typed query (13.5 Medium, the role's
    /// second weight) and C28's monogram initials at two initials (36 pt tile) and one (24 pt tile), which 2.2 lists
    /// as rows with no role of their own.
    package static var typographyStates: [String] {
        TextRole.allCases.map(\.rawValue) + ["searchField-query", "monogram-two-initials", "monogram-one-initial"]
    }

    /// Every text role, in its colour, on the surface it sits on; the search field's roles on the toolbar glass's
    /// stand-in over the band, and the monogram's initials on a hue tile.
    package static func typographyCells(appearance: DesignAppearance) -> [GalleryCell] {
        let roles = TextRole.allCases.map { role in
            let label = NSTextField(labelWithString: role.rawValue)
            var attributes = FabricFont.attributes(role)
            let background: GalleryBackground
            switch role.colour {
            case .role(.theme(let themed)):
                background = themed.rawValue.hasPrefix("rail") || themed.rawValue.hasPrefix("account") ? .field : (themed == .listSelectedText ? .listSelected : .listPane)
                attributes[.foregroundColor] = FabricColor.color(.theme(themed), contrast: ContrastSetting(appearance))
            case .role(.fixed(let fixed)):
                background = fixed == .monogramText ? .field : .card
                attributes[.foregroundColor] = FabricColor.color(.fixed(fixed), contrast: ContrastSetting(appearance))
            case .glass where role == .searchField:
                background = .field
                attributes[.foregroundColor] = dynamicColour(contrast: ContrastSetting(appearance), ToolbarStandIn.placeholder(in:))
            case .glass, .system, .inherent:
                background = .card
                attributes[.foregroundColor] = FabricColor.color(.fixed(.bodyText), contrast: ContrastSetting(appearance))
            }
            label.attributedStringValue = NSAttributedString(string: role.rawValue, attributes: attributes)
            label.sizeToFit()
            guard let fill = SpecimenFill(role: role) else {
                return cell(role.rawValue, label, background)
            }
            return cell(role.rawValue, fill.holder(for: label, appearance: appearance), background)
        }
        return roles + [searchQueryCell(appearance: appearance)] + MonogramInitialCount.allCases.reversed().map { monogramCell($0, appearance: appearance) }
    }

    /// The search field's typed query: 13.5 Medium in `toolbarGlassInk`'s stand-in on the toolbar glass's stand-in.
    private static func searchQueryCell(appearance: DesignAppearance) -> GalleryCell {
        let label = NSTextField(labelWithString: "")
        let font = FabricFont.font(size: TextRole.searchField.style.pointSize, weight: .medium, design: .standard)
        label.attributedStringValue = NSAttributedString(string: "searchField-query", attributes: [.font: font, .foregroundColor: dynamicColour(contrast: ContrastSetting(appearance), ToolbarStandIn.ink(in:))])
        label.sizeToFit()
        return cell("searchField-query", SpecimenFill.toolbarGlass.holder(for: label, appearance: appearance), .field)
    }

    /// C28's monogram initials for `initials` on a tile of the side that shows them (two from 28 pt, so 36; one on 24),
    /// in `monogramText` on the first hue's lower stop, Semibold at the share 2.2 gives.
    private static func monogramCell(_ initials: MonogramInitialCount, appearance: DesignAppearance) -> GalleryCell {
        let side: CGFloat = initials == .two ? 36 : 24
        let label = NSTextField(labelWithString: "")
        let text = initials == .two ? "NH" : "N"
        label.attributedStringValue = NSAttributedString(
            string: text, attributes: [.font: FabricFont.monogram(side: side, initials: initials), .foregroundColor: FabricColor.color(.fixed(.monogramText), contrast: ContrastSetting(appearance))])
        label.sizeToFit()
        let state = initials == .two ? "monogram-two-initials" : "monogram-one-initial"
        return cell(state, SpecimenFill.monogramTile(side: side).holder(for: label, appearance: appearance), .card)
    }

    /// Every colour role as a 64 x 28 swatch over its surface.
    package static func colourCells(appearance: DesignAppearance) -> [GalleryCell] {
        let fixed = ColourRole.allCases.map { role in
            cell(role.rawValue, Swatch(role: .fixed(role), appearance: appearance), .card)
        }
        let themed = ThemeColourRole.allCases.map { role in
            cell(role.rawValue, Swatch(role: .theme(role), appearance: appearance), role.rawValue.hasPrefix("list") ? .listPane : (role == .tabUnderline || role.rawValue.hasPrefix("jump") ? .card : .field))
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

    /// `window` on a desktop stand-in: a neutral mid-grey margin of 10 pt that neither the field nor `cardBackground`
    /// matches in any appearance, so a window's 20 pt corners and an edge-to-edge card's trailing edge show against it
    /// (2.9.12); in dark the gallery's own `cardBackground` would hide both.
    private static func onDesktop(_ window: NSView) -> NSView {
        let margin: CGFloat = 10
        let desktop = NSView(frame: CGRect(x: 0, y: 0, width: window.frame.width + margin * 2, height: window.frame.height + margin * 2))
        desktop.wantsLayer = true
        desktop.layer?.backgroundColor = desktopColour.color.cgColor
        window.setFrameOrigin(CGPoint(x: margin, y: margin))
        desktop.addSubview(window)
        return desktop
    }

    /// The desktop stand-in's grey, between the light and dark field and card values.
    package static let desktopColour = SRGBValue(hex: 0x8E8E93)

    /// An avatar of `side` showing `content` on `background`'s surface in `contrast`.
    private static func avatar(side: CGFloat, content: AvatarContent, on background: GalleryBackground, contrast: ContrastSetting) -> AvatarView {
        let view = AvatarView(side: side, surface: background.avatarSurface, contrast: contrast)
        view.show(content)
        return view
    }

    /// A cell.
    private static func cell(_ state: String, _ view: NSView, _ background: GalleryBackground) -> GalleryCell {
        GalleryCell(state: state, view: view, background: background)
    }
}

/// The review stand-ins of the toolbar's glass and of the roles the system draws on it (2.6.4, 2.6.12): the band's
/// glass is white 24 percent over the field, the search field's text `toolbarGlassInk` (#FFFFFF light, #FBEFFF dark)
/// and its placeholder `toolbarPlaceholder` (the same at 78 percent). Fabric sets no colour on the system's toolbar
/// items, so these exist only for the gallery's specimens; `GlassScreenCheck` item 1 measures the real ones on screen.
/// Each is given composited over what it sits on, so the specimen draws opaque colours (as 2.6.12 quotes the glass's
/// rendered value) and a render composites nothing translucent twice.
@MainActor
private enum ToolbarStandIn {
    /// The glass, white 24 percent, over the field of `appearance`.
    static func glass(in appearance: DesignAppearance) -> SRGBValue {
        SRGBValue(red: 1, green: 1, blue: 1, alpha: 0.24).over(GalleryBackground.field.colour(in: appearance))
    }

    /// `toolbarGlassInk`'s stand-in.
    static func ink(in appearance: DesignAppearance) -> SRGBValue {
        appearance.isDark ? SRGBValue(hex: 0xFBEFFF) : SRGBValue(hex: 0xFFFFFF)
    }

    /// `toolbarPlaceholder`'s stand-in, the ink at 78 percent, over the glass.
    static func placeholder(in appearance: DesignAppearance) -> SRGBValue {
        let ink = ink(in: appearance)
        return SRGBValue(red: ink.red, green: ink.green, blue: ink.blue, alpha: 0.78).over(glass(in: appearance))
    }
}

/// The fill a type specimen sits on when its role's colour is read only inside a pill, a tile or on glass (2.6.3,
/// 2.6.4, 2.6.5): the count pill's digits, the rail badge's digits and the account tile's letter are dark on light
/// fills, the search field's text sits on the toolbar's glass, and monogram initials on their hue, so on the bare
/// pane, field or card they would show nothing a reader could judge.
nonisolated private enum SpecimenFill {
    /// `listCount` on `listCountPill`.
    case listCountPill
    /// `railBadge` on the rail badge.
    case railBadge
    /// `accountTileInitial` on the account tile.
    case accountTile
    /// `searchField` on the toolbar glass's stand-in: the 28 pt capsule of 3.3.2.
    case toolbarGlass
    /// Monogram initials on a hue tile of `side` at C28's radius.
    case monogramTile(side: CGFloat)

    /// The fill `role`'s specimen needs, or `nil` when the role is read on the cell's own surface.
    init?(role: TextRole) {
        switch role {
        case .listCount: self = .listCountPill
        case .railBadge: self = .railBadge
        case .accountTileInitial: self = .accountTile
        case .searchField: self = .toolbarGlass
        default: return nil
        }
    }

    /// The shape's fill in `appearance`.
    @MainActor
    func fill(in appearance: DesignAppearance) -> SRGBValue {
        switch self {
        case .listCountPill: FabricColor.resolved(ThemeColourRole.listCountPill, in: appearance)
        case .railBadge: FabricColor.resolved(ThemeColourRole.railBadge, in: appearance)
        case .accountTile: FabricColor.resolved(ThemeColourRole.accountTile, in: appearance)
        case .toolbarGlass: ToolbarStandIn.glass(in: appearance)
        case .monogramTile: MonogramPalette.hues[0].bottom
        }
    }

    /// The shape's height: the pill's and badge's heights of 2.5, the rail tile's side, the search field's 28 pt
    /// capsule and the monogram tile's side.
    var height: CGFloat {
        switch self {
        case .listCountPill: FabricMetric.listCountPillHeight(.medium)
        case .railBadge: MetricToken.railBadge.numbers[0]
        case .accountTile: MetricToken.railTile.numbers[0]
        case .toolbarGlass: Self.searchFieldHeight
        case .monogramTile(let side): side
        }
    }

    /// The toolbar search field's height (3.3.2: a 28 pt capsule).
    static let searchFieldHeight: CGFloat = 28

    /// The label inside a filled shape: pills and the search capsule round to half their height with side padding,
    /// the tiles keep their corner radius, the account tile the label's own width when that is wider than the tile,
    /// and the monogram tile stays square.
    @MainActor
    func holder(for label: NSTextField, appearance: DesignAppearance) -> NSView {
        let padding: CGFloat
        let radius: CGFloat
        switch self {
        case .listCountPill:
            padding = FabricMetric.listCountPillPadding
            radius = height / 2
        case .railBadge:
            padding = MetricToken.railBadge.numbers[2]
            radius = height / 2
        case .accountTile:
            padding = 6
            radius = MetricToken.railTileRadius.numbers[0]
        case .toolbarGlass:
            padding = 10
            radius = height / 2
        case .monogramTile(let side):
            padding = 0
            radius = FabricMetric.avatarRadius(side: side)
        }
        let width: CGFloat
        if case .monogramTile(let side) = self {
            width = side
        } else {
            width = max(height, label.frame.width + padding * 2)
        }
        let fills = AppearanceValues(fill(in: .light), fill(in: .dark), fill(in: .highContrastLight), fill(in: .highContrastDark))
        let holder = SpecimenHolder(frame: CGRect(x: 0, y: 0, width: width, height: max(height, label.frame.height)), fills: fills, appearance: appearance)
        holder.layer?.cornerRadius = radius
        label.setFrameOrigin(CGPoint(x: ((width - label.frame.width) / 2).rounded(), y: ((holder.frame.height - label.frame.height) / 2).rounded()))
        holder.addSubview(label)
        return holder
    }
}

/// The filled shape a type specimen sits in, whose fill follows the appearance it draws in, again after every
/// appearance change.
@MainActor
private final class SpecimenHolder: NSView {
    /// The fill in each appearance.
    let fills: AppearanceValues<SRGBValue>
    /// The contrast of the sheet's display options.
    let contrast: ContrastSetting

    /// A holder of `frame` filled with `fills`, made on a sheet in `appearance`.
    init(frame: CGRect, fills: AppearanceValues<SRGBValue>, appearance: DesignAppearance) {
        self.fills = fills
        contrast = ContrastSetting(appearance)
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = fills.value(in: appearance).color.cgColor
    }

    /// Holders are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Re-resolves the fill in the appearance the holder now draws in.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = fills.value(in: DesignAppearance(effectiveAppearance, contrast: contrast)).color.cgColor
    }
}

/// One person of 5.2's cast.
nonisolated package struct GalleryPerson: Sendable, Hashable {
    /// The Matrix user ID.
    package let id: String
    /// The display name.
    package let name: String
}

/// A colour swatch: a rounded rectangle filled with one role's value inside a mid-grey outline, so a value equal to
/// the surface or a role that draws nothing in an appearance still shows where it is. The fill is resolved in the
/// appearance the swatch draws in, again after every appearance change.
@MainActor
private final class Swatch: NSView {
    /// The role shown.
    let role: PaintRole
    /// The contrast of the sheet's display options.
    let contrast: ContrastSetting

    /// A swatch of `role` on a sheet made in `appearance`.
    init(role: PaintRole, appearance: DesignAppearance) {
        self.role = role
        contrast = ContrastSetting(appearance)
        super.init(frame: CGRect(x: 0, y: 0, width: 64, height: 28))
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.borderColor = SRGBValue(hex: 0x808080).color.cgColor
        fill(in: appearance)
    }

    /// Swatches are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Re-resolves the fill in the appearance the swatch now draws in.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        fill(in: DesignAppearance(effectiveAppearance, contrast: contrast))
    }

    /// Fills with the role's value in `appearance`.
    private func fill(in appearance: DesignAppearance) {
        layer?.backgroundColor = FabricColor.resolved(role, in: appearance).color.cgColor
    }
}

/// A colour that takes `value` of the appearance it draws in, at `contrast`: for the gallery's stand-ins of system
/// colours, which are values of an appearance rather than roles. The four values are worked out once, here.
@MainActor
func dynamicColour(contrast: ContrastSetting, _ value: (DesignAppearance) -> SRGBValue) -> NSColor {
    let values = AppearanceValues(value(.light), value(.dark), value(.highContrastLight), value(.highContrastDark))
    return NSColor(name: nil) { appearance in
        values.value(in: DesignAppearance(appearance, contrast: contrast)).color
    }
}

/// The stand-in of C40's message row inside the text size example card (3.24, 5.7): Ava Chen's 36 pt default avatar
/// (C28's renderer, drawn by SwiftUI, since the hosted card is drawn by SwiftUI), her name, "9:41 AM" and one line of
/// text in the transcript's roles at `scale`, so the card grows with the step.
private struct ExampleMessageRow: View {
    /// The step the row is drawn at.
    let scale: TranscriptScale
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The row.
    var body: some View {
        HStack(alignment: .top, spacing: FabricMetric[.avatarToText]) {
            Image(nsImage: ((try? UserId(Self.ava)).map { AvatarContent.defaultAvatar(userID: $0) } ?? .personNotKnown).image(side: Self.avatar))
                .resizable().frame(width: Self.avatar, height: Self.avatar)
                .clipShape(RoundedRectangle(cornerRadius: FabricMetric.avatarRadius(side: Self.avatar), style: .continuous)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    text("Ava Chen", role: .senderName)
                    text("9:41\u{202F}AM", role: .messageTime)
                }
                text("The new header spacing works. Can we ship it Thursday?", role: .messageBody)
            }
        }
    }

    /// Ava Chen's Matrix ID, which picks her monogram's hue.
    private static let ava = "@ava:example.org"
    /// C40's avatar side.
    private static let avatar: CGFloat = 36

    /// `string` in `role` at the row's step, in the role's colour.
    private func text(_ string: String, role: TextRole) -> some View {
        let colour: PaintRole = if case .role(let paint) = role.colour { paint } else { .fixed(.bodyText) }
        return Text(string).font(Font(FabricFont.font(role, scale: scale))).foregroundStyle(Color(nsColor: FabricColor.color(colour, contrast: contrast)))
    }
}
