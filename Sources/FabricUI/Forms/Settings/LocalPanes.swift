internal import FabricAccount
internal import FabricCore
internal import FabricMedia
internal import FabricSearch
internal import AppKit
internal import FabricStrings
internal import Foundation
internal import SwiftUI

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
    /// "Show link previews".
    package static var showLinkPreviews: String { L10n.settingsShowLinkPreviews() }
    /// Its help.
    package static var showLinkPreviewsHelp: String { L10n.settingsShowLinkPreviewsHelp() }
    /// "Also in encrypted conversations".
    package static var encryptedLinkPreviews: String { L10n.settingsEncryptedLinkPreviews() }
    /// Its help.
    package static var encryptedLinkPreviewsHelp: String { L10n.settingsEncryptedLinkPreviewsHelp() }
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
    /// Open Privacy Settings….
    package static let openPrivacySettings = "Open Privacy Settings…"
    /// The screen share line.
    package static let screenShare = "macOS asks before your first screen share."
    /// The microphone banner.
    package static let microphoneBanner = "Fabric can't use your microphone, so calls can't send your voice."
    /// Logs.
    package static let logs = "Logs"
    /// Advanced › Message search.
    package static let messageSearch = "Message search"
    /// Switch to the earlier engine.
    package static let useEarlierSearch = "Use Earlier Search"
    /// Switch to the new engine.
    package static let useNewSearch = "Use New Search"
    /// The next launch will use the new engine.
    package static let newSearchAfterReopening = "Fabric will use the new search the next time you open it."
    /// The next launch will use the earlier engine.
    package static let earlierSearchAfterReopening = "Fabric will use the earlier search the next time you open it."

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

/// Settings › Appearance (3.24.9): the theme (Aubergine, the default, or one the person brought in as a file, 2.7.6),
/// then text size, Slack's select over the seven steps, with its example message. No colour mode or font menu; the
/// conversation list's density is left out until the list follows it.
struct AppearancePane: View {
    /// The app-wide rows.
    let model: SettingsLocalModel
    /// The theme rows.
    let themes: ThemeSettingsModel

    /// The pane.
    var body: some View {
        let values = model.values
        VStack(alignment: .leading, spacing: 0) {
            ThemeRows(model: themes)
            PrefsSectionDivider()
            PrefsSection(LocalPaneCopy.textSize, description: LocalPaneCopy.textSizeDescription) {
                PrefsTextSizeRow(
                    LocalPaneCopy.textSize, scale: Binding(get: { model.values.textScale }, set: { scale in model.change { $0.textScale = scale } }),
                    itemTitle: LocalPaneCopy.step)
                PrefsExampleCard(SettingsCopy.example) { ExampleMessage(scale: values.textScale) }
            }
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
    let activity: ActivityLinesPlacement

    /// The pane.
    var body: some View {
        let values = model.values
        VStack(alignment: .leading, spacing: 0) {
            PrefsSection(LocalPaneCopy.linkPreviews) {
                switch model.facts.linkPreviews {
                case .offered:
                    PrefsCheckboxRow(
                        LocalPaneCopy.showLinkPreviews, help: LocalPaneCopy.showLinkPreviewsHelp,
                        isOn: Binding(get: { model.values.linkPreviews.shown == .on }, set: { on in model.change { $0.linkPreviews.shown = on ? .on : .off } }))
                    PrefsCheckboxRow(
                        LocalPaneCopy.encryptedLinkPreviews, help: LocalPaneCopy.encryptedLinkPreviewsHelp,
                        isOn: Binding(
                            get: { model.values.linkPreviews.inEncryptedRooms == .on },
                            set: { on in model.change { $0.linkPreviews.inEncryptedRooms = on ? .on : .off } }),
                        placement: .dependent(parent: values.linkPreviews.shown == .on ? .on : .off))
                case .guestsOnly:
                    PrefsText(GuestCopy.needsFullAccount(.linkPreviews), role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                case .notOfferedByServer:
                    PrefsText(LocalPaneCopy.linkPreviewsNotOffered, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                }
            }
            PrefsSectionDivider()
            PrefsSection(LocalPaneCopy.media) {
                PrefsPopUpRow(
                    LocalPaneCopy.downloadLabel, items: LocalPaneCopy.limits,
                    selection: Binding(
                        get: { SettingsLocalPanes.limits.firstIndex(of: values.downloadLimit) ?? 1 },
                        set: { index in model.change { $0.downloadLimit = SettingsLocalPanes.limits[index] } }),
                    help: LocalPaneCopy.downloadHelp)
                PrefsStatusLine(LocalPaneCopy.mediaCache(model.facts.mediaCache), button: PrefsButton(LocalPaneCopy.clearMediaCache, action: model.actions.clearMediaCache))
                if model.facts.mediaCacheNotCleared {
                    PrefsErrorLine(LocalPaneCopy.mediaCacheNotCleared, retry: model.actions.clearMediaCache).padding(.top, 6)
                }
            }
            PrefsSectionDivider()
            PrefsSection(LocalPaneCopy.typing) {
                PrefsCheckboxRow(
                    LocalPaneCopy.correctSpelling, help: LocalPaneCopy.correctSpellingHelp,
                    isOn: Binding(get: { model.values.correctsSpelling }, set: { on in model.change { $0.correctsSpelling = on } }))
            }
            switch activity {
            case .notOffered:
                EmptyView()
            case .noAccount:
                PrefsSectionDivider()
                PrefsText(SettingsCopy.signInFirst, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            case .account(let section, let picker):
                PrefsSectionDivider()
                if let picker {
                    picker.padding(.bottom, 16)
                }
                ActivityLinesSection(model: section)
            }
        }
    }
}

/// Where Messages & media's activity section stands (DESIGN 3.8.8.4).
@MainActor
enum ActivityLinesPlacement {
    /// The window does not offer the section (`InterfaceParts.activityLinesOffered`): nothing is drawn.
    case notOffered
    /// No account is signed in: the section's place says to sign in.
    case noAccount
    /// The chosen account's section, with the Account pop-up when two or more accounts are signed in.
    case account(ActivityLinesSettingsModel, picker: AnyView?)
}

/// Settings › Calls (3.24.10): the camera of the next call and the capture permissions, read without asking. A pinned
/// camera that is not connected shows System Default, as the call falls back to it.
struct CallsPane: View {
    /// The app-wide rows.
    let model: SettingsLocalModel

    /// The pane.
    var body: some View {
        let facts = model.facts
        VStack(alignment: .leading, spacing: 0) {
            if facts.microphone == .notAllowed {
                PrefsBannerRow(
                    kind: .warning, text: BannerText(title: LocalPaneCopy.microphoneBanner, body: ""),
                    action: StateAction(title: LocalPaneCopy.openPrivacySettings) { model.actions.openPrivacySettings(.microphone) })
            }
            PrefsSection(LocalPaneCopy.camera) {
                SectionPopUpRow(
                    label: LocalPaneCopy.camera, items: [LocalPaneCopy.systemDefault] + facts.cameras.map(\.name),
                    selection: Binding(
                        get: { CameraRow.index(of: model.values.camera, in: facts.cameras) },
                        set: { index in model.change { $0.camera = CameraRow.camera(at: index, in: facts.cameras) } }),
                    help: LocalPaneCopy.cameraHelp)
            }
            PrefsSectionDivider()
            PrefsSection(LocalPaneCopy.permissions) {
                VStack(alignment: .leading, spacing: 8) {
                    permission(.camera, facts.camera)
                    permission(.microphone, facts.microphone)
                    PrefsText(LocalPaneCopy.screenShare, role: .prefsHelp, colour: .fixed(.metaText))
                }
            }
        }
    }

    /// One permission's status line, with Open Privacy Settings… while it is not allowed.
    private func permission(_ pane: CapturePrivacyPane, _ state: CapturePermissionState) -> some View {
        PrefsStatusLine(
            LocalPaneCopy.permission(pane, state),
            button: state == .notAllowed ? PrefsButton(LocalPaneCopy.openPrivacySettings) { model.actions.openPrivacySettings(pane) } : nil)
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

/// Settings › Advanced (3.24.12): the message search choice and Export Logs.
struct AdvancedPane: View {
    /// The app-wide settings.
    let model: SettingsLocalModel
    /// Export Logs….
    let logs: LogExportModel
    /// The save panel.
    let chooser: any FileChoosing

    /// The pane.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PrefsSection(LocalPaneCopy.messageSearch) {
                let usesNewSearch = model.values.searchEngine == .searchFile
                PrefsButtonRow([
                    PrefsButton(usesNewSearch ? LocalPaneCopy.useEarlierSearch : LocalPaneCopy.useNewSearch) {
                        model.change { $0.searchEngine = usesNewSearch ? .blindIndex : .searchFile }
                    },
                ])
                PrefsText(
                    usesNewSearch ? LocalPaneCopy.newSearchAfterReopening : LocalPaneCopy.earlierSearchAfterReopening,
                    role: .prefsHelp, colour: .fixed(.metaText))
            }
            PrefsSection(LocalPaneCopy.logs) {
                LogExportRows(model: logs, chooser: chooser)
            }
        }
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
    /// C40's avatar side.
    private static let avatar: CGFloat = 36

    /// The row.
    var body: some View {
        HStack(alignment: .top, spacing: FabricMetric[.avatarToText]) {
            Image(
                nsImage: ((try? UserId(Self.ava)).map { AvatarContent.defaultAvatar(userID: $0) } ?? .personNotKnown).image(side: Self.avatar)
            )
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
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// `string` in `role` at the step, in the role's colour.
    private func text(_ string: String, role: TextRole) -> some View {
        let colour: PaintRole = if case .role(let paint) = role.colour { paint } else { .fixed(.bodyText) }
        return Text(string).font(Font(FabricFont.font(role, scale: scale))).foregroundStyle(Color(nsColor: FabricColor.color(colour, contrast: contrast)))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A pop-up row without a label line of its own, whose section title names it (C69): the `NSPopUpButton` at `.large`,
/// as wide as its widest item, at least 240 pt and at most the measure, then help 4 pt under it.
struct SectionPopUpRow: View {
    /// The accessibility label (the section title).
    let label: String
    /// The items.
    let items: [String]
    /// The chosen item.
    @Binding var selection: Int
    /// The help line.
    let help: String?

    /// The row.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PopUpButton(items: items, selection: $selection).controlSize(.large).frame(minWidth: 240, maxWidth: PreferencesRows.measure, alignment: .leading)
                .fixedSize().accessibilityLabel(label)
            if let help {
                PrefsText(help, role: .prefsHelp, colour: .fixed(.metaText)).padding(.top, 4)
            }
        }
        .padding(.bottom, 10)
    }
}
