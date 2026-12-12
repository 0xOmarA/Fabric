internal import FabricAccount
internal import FabricCore
internal import FabricMedia
internal import AppKit
internal import FabricStrings
internal import Foundation
internal import SwiftUI
internal import FabricComponents

/// The sentences of the app-wide panes (3.24.7, 3.24.9, 3.24.10, 3.24.12). Messages & Media's come from
/// `Localization/en.strings` in the user's language (ES 1.8.13).
nonisolated package enum LocalPaneCopy {
    /// Appearance › Text size.
    package static let textSize = "Text size"
    /// Its description.
    package static let textSizeDescription = "Message text in conversations and threads."
    /// Link previews.
    package static var linkPreviews: String { L10n.settingsLinkPreviews() }
    /// "Typing".
    package static var typing: String { L10n.settingsTyping() }
    /// "Correct spelling automatically".
    package static var correctSpelling: String { L10n.settingsCorrectSpelling() }
    /// What turning it off does.
    package static var correctSpellingHelp: String { L10n.settingsCorrectSpellingHelp() }
    /// "Emoji".
    package static var emoji: String { L10n.settingsEmoji() }
    /// "Show one-click reactions on messages".
    package static var showOneClickReactions: String { L10n.settingsShowOneClickReactions() }
    /// "Show link previews".
    package static var showLinkPreviews: String { L10n.settingsShowLinkPreviews() }
    /// Its help.
    package static var showLinkPreviewsHelp: String { L10n.settingsShowLinkPreviewsHelp() }
    /// The line in place of the rows when no account's server offers previews.
    package static var linkPreviewsNotOffered: String { L10n.settingsLinkPreviewsNotOffered() }
    /// Media.
    package static var media: String { L10n.settingsMedia() }
    /// The download limit's label.
    package static var downloadLabel: String { L10n.settingsDownloadLabel() }
    /// Its help.
    package static var downloadHelp: String { L10n.settingsDownloadHelp() }
    /// Clear Media Cache….
    package static var clearMediaCache: String { L10n.settingsClearMediaCache() }
    /// Calls › Camera.
    package static let camera = "Camera"
    /// The default camera.
    package static let systemDefault = "System default"
    /// The camera's help.
    package static let cameraHelp = "The camera your next call uses. Microphone and speakers follow System Settings › Sound."
    /// Calls › Permissions.
    package static let permissions = "Permissions"
    /// The screen share line.
    package static let screenShare = "macOS asks before your first screen share."
    /// Explain an unavailable preview alongside any microphone warning, before the device controls.
    package static func callWarning(camera: CapturePermissionState, microphone: CapturePermissionState) -> String? {
        switch (camera, microphone) {
        case (.notAllowed, .notAllowed): "Fabric can't use your camera or microphone. Check Permissions below to enable video and audio."
        case (.notAllowed, _): "Fabric can't use your camera. Check Permissions below to enable video."
        case (_, .notAllowed): "Fabric can't use your microphone, so calls can't send your voice. See Permissions below."
        default: nil
        }
    }
    /// Logs.
    package static let logs = "Logs"

    /// The download limit's items, in `SettingsLocalPanes.limits`' order: Never, then each limit in whole megabytes.
    package static var limits: [String] {
        SettingsLocalPanes.limits.map { bytes in
            bytes == 0 ? L10n.settingsDownloadNever() : L10n.settingsDownloadUpTo(megabytes: Int(bytes / SettingsLocalPanes.megabyte))
        }
    }

    /// The line under the media cache's row when Clear Media Cache… could not remove everything (fourth audit S-C7).
    package static let mediaCacheNotCleared = "Fabric couldn't clear all of the media cache. Some downloaded files are still on this Mac."

    /// The media cache line.
    package static func mediaCache(_ use: MediaCacheUse) -> String {
        switch use {
        case .measuring: L10n.settingsMediaCacheMeasuring()
        case .clearing: L10n.settingsMediaCacheClearing()
        case .measured(let bytes): L10n.settingsMediaCacheUsage(size: size(bytes))
        case .unreadable: L10n.settingsMediaCacheUnreadable()
        }
    }

    /// A size in the system's file style, in figures ("0 KB", never "Zero KB").
    package static func size(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: bytes)
    }

    /// A capture permission's line.
    package static func permission(_ pane: CapturePrivacyPane, _ state: CapturePermissionState) -> String {
        let name = pane == .camera ? "Camera" : "Microphone"
        return switch state {
        case .allowed: "\(name): allowed"
        case .notAllowed: "\(name): not allowed"
        case .notAsked: "\(name): Fabric asks when a call first needs it"
        }
    }

    /// Names the privacy destination before opening it.
    package static func privacyAction(_ pane: CapturePrivacyPane) -> String {
        switch pane {
        case .camera: "Camera Privacy…"
        case .microphone: "Microphone Privacy…"
        }
    }

    /// A text size step's name in its select: its body size, the default marked.
    package static func step(_ scale: TranscriptScale) -> String {
        let points = Int(scale.bodyPointSize)
        return scale == .standard ? "\(points) pt (default)" : "\(points) pt"
    }
}

/// The app-wide panes' fixed choices.
nonisolated package enum SettingsLocalPanes {
    /// The download limits, in bytes, in the pop-up's order.
    package static let limits: [Int64] = [0, 1_048_576, 5_242_880, 20_971_520]
    /// The bytes of a megabyte, the unit the limits' items name.
    static let megabyte: Int64 = 1_048_576
}

/// Settings › Appearance (3.24.9): color mode, the sidebar theme and the transcript's text size with an example.
struct AppearancePane: View {
    /// The app-wide rows.
    let model: SettingsLocalModel
    /// The theme rows.
    let themes: ThemeSettingsModel
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The pane.
    var body: some View {
        let values = model.values
        PrefsSectionStack {
            PrefsSection(L10n.settingsColorMode(), description: L10n.settingsColorModeDescription()) {
                // Slack's three outline buttons, in its order: Light, Dark, then the one that follows the Mac.
                HStack(spacing: Self.tileGap) {
                    ForEach([AppAppearancePreference.light, .dark, .auto], id: \.self) { mode in
                        PrefsChoiceTile(Self.modeTitle(mode), chosen: values.appearance == mode, layout: .centred) {
                            model.change { $0.appearance = mode }
                        } mark: {
                            PrefsChoiceTile<EmptyView>.glyph(Self.modeGlyph(mode), side: 18, contrast: contrast)
                        }
                    }
                }
            }
            ThemeRows(model: themes)
            PrefsSection(LocalPaneCopy.textSize, description: LocalPaneCopy.textSizeDescription) {
                PrefsTextSizeRow(
                    LocalPaneCopy.textSize, scale: Binding(get: { model.values.textScale }, set: { scale in model.change { $0.textScale = scale } }),
                    itemTitle: LocalPaneCopy.step)
                PrefsExampleCard(SettingsCopy.example) { ExampleMessage(scale: values.textScale) }
            }
        }
    }

    /// The gap between Slack's choice tiles.
    static let tileGap: CGFloat = 8

    /// Slack's glyph for each colour mode.
    private static func modeGlyph(_ mode: AppAppearancePreference) -> SlackComposerGlyph {
        switch mode {
        case .auto: .prefsAccessibility
        case .dark: .modeDark
        case .light: .modeLight
        }
    }

    /// Names each colour mode.
    private static func modeTitle(_ mode: AppAppearancePreference) -> String {
        switch mode {
        case .auto: L10n.settingsColorModeAuto()
        case .dark: L10n.settingsColorModeDark()
        case .light: L10n.settingsColorModeLight()
        }
    }
}

/// Settings › Accessibility, with a local animation choice or the Mac's setting.
struct AccessibilityPane: View {
    /// The app-wide rows.
    let model: SettingsLocalModel
    /// Whether the Mac plays animated images now, followed while the pane shows.
    @State private var systemPlays = AccessibilityNotificationIsland.animatedImagesEnabled

    /// The animation choice in the display section; while it follows the Mac, a line says what the Mac's setting does now
    /// and where it is (C-397).
    var body: some View {
        let choices = AnimatedImagePreference.allCases
        let followsSystem = model.values.animatedImagePreference == .system
        // The pane's one choice is its section's title, as Camera's and Text Size's are: a second bold line under a title
        // read as two equal labels, and "Other display options" named a first section the pane never had (A106).
        PrefsSection(L10n.settingsAllowAnimatedImages(), leads: true) {
            SectionPopUpRow(
                label: L10n.settingsAllowAnimatedImages(), items: choices.map(Self.title),
                selection: Binding(
                    get: { choices.firstIndex(of: model.values.animatedImagePreference) ?? choices.startIndex },
                    set: { index in
                        guard choices.indices.contains(index) else {
                            return
                        }
                        model.change { $0.animatedImagePreference = choices[index] }
                    }),
                help: followsSystem ? Self.systemLine(plays: systemPlays) : nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: AccessibilityNotificationIsland.animatedImagesEnabledDidChangeNotification)) { _ in
            systemPlays = AccessibilityNotificationIsland.animatedImagesEnabled
        }
    }

    /// What following the Mac means now.
    static func systemLine(plays: Bool) -> String {
        plays ? L10n.settingsAnimatedImagesSystemPlays() : L10n.settingsAnimatedImagesSystemStill()
    }

    /// The name of the local choice in the menu.
    private static func title(_ preference: AnimatedImagePreference) -> String {
        switch preference {
        case .system: L10n.settingsAnimatedImagesFollowSystem()
        case .on: L10n.settingsAnimatedImagesOn()
        case .off: L10n.settingsAnimatedImagesOff()
        }
    }
}

/// Settings › Messages & Media (3.24.7): link previews and media, where Slack keeps its preview settings (Messages &
/// media › Inline media & links). "Show link previews" is on by default; its dependent "Also in encrypted conversations"
/// is off by default and says what turning it on shares. Typing's "Correct spelling automatically" is on by default, as
/// the system's text fields start; off, no message box replaces a word or applies a text replacement, and misspelt words
/// are still underlined (Slack keeps its spelling choice in Language & Region; Fabric has no such pane). The rows give way to one line when every signed-in account is
/// a guest (a guest never previews, ES 1.4.7) or every full account's server is known to offer no previews: never a
/// control nothing can honour. Read receipts are left out until the app follows them. After the app-wide sections, the
/// chosen account's activity choices (DESIGN 3.8.8.4), headed by the Account pop-up with two or more accounts, as
/// Notifications heads its per-account sections.
struct MessagesAndMediaPane: View {
    /// The app-wide rows.
    let model: SettingsLocalModel
    /// The chosen account's activity section.
    let activity: ActivityLinesSectionChoice
    /// The picker shared with the other account-specific Settings panes.
    let accountPicker: SettingsAccountPopUp?

    /// The pane.
    var body: some View {
        let values = model.values
        PrefsSectionStack {
            PrefsSection(L10n.settingsMessageReceipts()) {
                PrefsCheckboxRow(
                    L10n.settingsShowMessageReceipts(), help: L10n.settingsShowMessageReceiptsHelp(),
                    isOn: Binding(get: { model.values.showsMessageReceipts }, set: { on in model.change { $0.showsMessageReceipts = on } }))
            }
            PrefsSection(LocalPaneCopy.linkPreviews) {
                switch model.facts.linkPreviews {
                case .offered:
                    PrefsCheckboxRow(
                        LocalPaneCopy.showLinkPreviews, help: LocalPaneCopy.showLinkPreviewsHelp,
                        isOn: Binding(get: { model.values.linkPreviews.shown == .on }, set: { on in model.change { $0.linkPreviews.shown = on ? .on : .off } }))
                case .guestsOnly:
                    PrefsText(GuestCopy.needsFullAccount(.linkPreviews), role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                case .notOfferedByServer:
                    PrefsText(LocalPaneCopy.linkPreviewsNotOffered, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                }
            }
            PrefsSection(LocalPaneCopy.media) {
                PrefsPopUpRow(
                    LocalPaneCopy.downloadLabel, items: LocalPaneCopy.limits,
                    selection: Binding(
                        get: { SettingsLocalPanes.limits.firstIndex(of: values.downloadLimit) ?? 1 },
                        set: { index in model.change { $0.downloadLimit = SettingsLocalPanes.limits[index] } }),
                    help: LocalPaneCopy.downloadHelp)
                let clearing = model.facts.mediaCache == .clearing
                // An empty cache offers nothing to clear (C-275: the button stayed at 0 bytes).
                let empty = model.facts.mediaCache == .measured(0)
                PrefsStatusLine(LocalPaneCopy.mediaCache(model.facts.mediaCache),
                                button: empty ? nil : PrefsButton(LocalPaneCopy.clearMediaCache, action: model.actions.clearMediaCache),
                                placement: .trailingWhenFits)
                    .disabled(clearing)
                if model.facts.mediaCacheNotCleared, !clearing {
                    PrefsErrorLine(LocalPaneCopy.mediaCacheNotCleared, retry: model.actions.clearMediaCache).padding(.top, 6)
                }
            }
            PrefsSection(LocalPaneCopy.typing) {
                PrefsCheckboxRow(
                    LocalPaneCopy.correctSpelling, help: LocalPaneCopy.correctSpellingHelp,
                    isOn: Binding(get: { model.values.correctsSpelling }, set: { on in model.change { $0.correctsSpelling = on } }))
            }
            PrefsSection(LocalPaneCopy.emoji) {
                PrefsCheckboxRow(
                    LocalPaneCopy.showOneClickReactions,
                    isOn: Binding(get: { model.values.showsOneClickReactions }, set: { on in model.change { $0.showsOneClickReactions = on } }))
                PrefsExampleCard(SettingsCopy.example) {
                    // Slack sits this example's row a little lower and further in than the text size one.
                    ExampleMessage(scale: model.values.textScale)
                        .padding(.top, 2)
                        .padding(.leading, 1)
                } accessory: {
                    ExampleHoverBar(oneClick: model.values.showsOneClickReactions)
                }
            }
            switch activity {
            case .notOffered:
                EmptyView()
            case .noAccount:
                PrefsText(SettingsCopy.signInFirst, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            case .account(let contents):
                VStack(alignment: .leading, spacing: 0) {
                    if let accountPicker {
                        accountPicker.padding(.bottom, 16)
                    }
                    switch contents {
                    case .waiting(let message):
                        PrefsText(message, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                    case .ready(let section):
                        ActivityLinesSection(model: section)
                    }
                }
            }
        }
    }
}

/// Settings › Calls (3.24.10): the camera of the next call and the capture permissions, read without asking. A pinned
/// camera that is not connected shows System Default, as the call falls back to it.
struct CallsPane: View {
    /// The app-wide rows.
    let model: SettingsLocalModel
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The pane.
    var body: some View {
        let facts = model.facts
        VStack(alignment: .leading, spacing: 0) {
            if let warning = LocalPaneCopy.callWarning(camera: facts.camera, microphone: facts.microphone) {
                PrefsBannerRow(kind: .warning, text: BannerText(title: warning, body: ""))
            }
            PrefsSectionStack {
                PrefsSection(LocalPaneCopy.camera) {
                    if facts.camera == .notAllowed {
                        // Slack's empty preview while the camera is blocked.
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color(nsColor: FabricColor.color(.fixed(.suggestionFill), contrast: contrast)))
                            .frame(width: 440, height: 260)
                            .padding(.bottom, 6)
                            .accessibilityHidden(true)
                    }
                    PrefsPopUpRow(
                        label: LocalPaneCopy.camera, items: [LocalPaneCopy.systemDefault] + CallCameraLabels.names(for: facts.cameras),
                        selection: Binding(
                            get: { CameraRow.index(of: model.values.camera, in: facts.cameras) },
                            set: { index in model.change { $0.camera = CameraRow.camera(at: index, in: facts.cameras) } }),
                        help: LocalPaneCopy.cameraHelp)
                        .deviceSelect()
                }
                PrefsSection(LocalPaneCopy.permissions) {
                    VStack(alignment: .leading, spacing: 8) {
                        permission(.camera, facts.camera)
                        permission(.microphone, facts.microphone)
                        PrefsText(LocalPaneCopy.screenShare, role: .prefsHelp, colour: .fixed(.metaText))
                    }
                }
            }
        }
    }

    /// A denied permission offers its own System Settings destination.
    private func permission(_ pane: CapturePrivacyPane, _ state: CapturePermissionState) -> some View {
        PrefsStatusLine(
            LocalPaneCopy.permission(pane, state),
            button: state == .notAllowed ? PrefsButton(LocalPaneCopy.privacyAction(pane)) { model.actions.openPrivacySettings(pane) } : nil,
            placement: .trailingWhenFits)
    }
}

/// The Camera pop-up's items: System Default, then each connected camera; the choice is the camera's `uniqueID`, so a
/// change of the list never moves it to another device.
nonisolated package enum CameraRow {
    /// The pop-up index of `pinned` among `cameras`: System Default (0) when nothing is pinned or the pinned camera is not
    /// connected.
    package static func index(of pinned: String?, in cameras: [CameraDescription]) -> Int {
        guard let pinned, let index = cameras.firstIndex(where: { $0.uniqueID == pinned }) else {
            return 0
        }
        return index + 1
    }

    /// The camera the pop-up's `index` names: nil for System Default.
    package static func camera(at index: Int, in cameras: [CameraDescription]) -> String? {
        index > 0 && index <= cameras.count ? cameras[index - 1].uniqueID : nil
    }
}

/// Settings › Advanced (3.24.12): Export Logs.
struct AdvancedPane: View {
    /// The app-wide settings.
    let model: SettingsLocalModel
    /// Export Logs….
    let logs: LogExportModel
    /// The save panel.
    let chooser: any FileChoosing

    /// The pane.
    var body: some View {
        PrefsSectionStack {
            PrefsSection(LocalPaneCopy.logs) {
                LogExportRows(model: logs, chooser: chooser)
            }
        }
    }
}

/// The transcript's hover bar over the one-click reactions example: Slack's three reactions first while they are on,
/// then the message actions. It is a picture of the bar, so it takes no clicks and VoiceOver skips it.
struct ExampleHoverBar: View {
    /// Whether one-click reactions are on.
    let oneClick: Bool

    /// The cells a message from someone else shows in the transcript.
    static func cells(oneClick: Bool) -> [TimelineHoverBar.Cell] {
        let reactions = oneClick ? RecentReactions.list(of: []).prefix(3).map { TimelineHoverBar.Cell.emoji($0) } : []
        return reactions + [.addReaction, .replyInThread, .forward, .more]
    }

    /// The bar at its own size.
    var body: some View {
        let cells = Self.cells(oneClick: oneClick)
        ExampleHoverBarHost(cells: cells)
            .frame(width: TimelineHoverBar.width(of: cells), height: TimelineHoverBar.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Hosts the transcript's own hover bar showing `cells`.
private struct ExampleHoverBarHost: NSViewRepresentable {
    /// The cells.
    let cells: [TimelineHoverBar.Cell]

    /// The bar, out of what VoiceOver reads.
    func makeNSView(context: Context) -> TimelineHoverBar {
        let bar = TimelineHoverBar()
        bar.setAccessibilityElement(false)
        return bar
    }

    /// Shows the cells.
    func updateNSView(_ bar: TimelineHoverBar, context: Context) {
        if bar.cells != cells {
            bar.show(cells, disabled: [])
        }
        bar.reveal(fade: 0)
    }
}

/// The text size example (3.24.9): one C40 message row, Ava Chen's 36 pt monogram, her name, "9:41 AM" and one line,
/// drawn at the chosen step so the card grows with it.
struct ExampleMessage: View {
    /// The step.
    let scale: TranscriptScale
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// Ava Chen's Matrix ID, which picks her monogram's hue.
    private static let ava = "@ava:example.org"
    /// Shows the selected type size with the C40 portrait and text roles.
    var body: some View {
        MessageExampleRow(
            sender: text("Ava Chen", role: .senderName), time: text("9:41\u{202F}AM", role: .messageTime),
            message: text("The new header spacing works. Can we ship it Thursday?", role: .messageBody),
            avatarGap: FabricMetric[.avatarToText]
        ) {
            PersonPictureHost((try? UserId(Self.ava)).map { .generated($0) } ?? .unknown, size: .avatar(TimelineRowMetrics.avatarSide))
        }
        // Slack's example sits a little further in from the card's padding than a transcript row does.
        .padding(.leading, 5)
        .padding(.vertical, 3.5)
    }

    /// Resolves the same role and selected scale the preview presents.
    private func text(_ string: String, role: TextRole) -> MessageExampleText {
        let colour: PaintRole = if case .role(let paint) = role.colour { paint } else { .fixed(.bodyText) }
        return MessageExampleText(
            string, font: Font(FabricFont.font(role, scale: scale)), ink: Color(nsColor: FabricColor.color(colour, contrast: contrast)))
    }
}
