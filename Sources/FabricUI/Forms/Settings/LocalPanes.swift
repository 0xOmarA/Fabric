internal import FabricCore
internal import AppKit
internal import Foundation
internal import SwiftUI

/// The sentences of the app-wide panes (3.24.7, 3.24.9, 3.24.10, 3.24.12).
nonisolated package enum LocalPaneCopy {
    /// Appearance › Text size.
    package static let textSize = "Text size"
    /// Its description.
    package static let textSizeDescription = "Message text in conversations and threads."
    /// Appearance › Conversation list.
    package static let conversationList = "Conversation list"
    /// The compact density.
    package static let compact = "Compact"
    /// The standard density.
    package static let standard = "Standard"
    /// The standard density's help.
    package static let standardHelp = "Shows a preview of the latest message under each name."
    /// Messages & Media › Conversations.
    package static let conversations = "Conversations"
    /// Show Joins and Leaves.
    package static let joinsAndLeaves = "Show Joins and Leaves"
    /// Its help.
    package static let joinsAndLeavesHelp = "Each conversation can change this in its details."
    /// Read receipts.
    package static let readReceipts = "Read receipts"
    /// Send read receipts.
    package static let sendReadReceipts = "Send read receipts"
    /// Its help.
    package static let sendReadReceiptsHelp =
        "Also sends typing notifications. When this is off, people can't see that you've read their messages or that you're typing."
    /// Link previews.
    package static let linkPreviews = "Link previews"
    /// Show link previews in unencrypted conversations.
    package static let showLinkPreviews = "Show link previews in unencrypted conversations"
    /// Its help.
    package static let linkPreviewsHelp = "Your server fetches a preview of the first link in a message. Encrypted conversations never show previews."
    /// The guest line of Messages & Media.
    package static let guestLine = "Guest accounts don't send read receipts or show link previews."
    /// Media.
    package static let media = "Media"
    /// The download limit's label.
    package static let downloadLabel = "Download encrypted pictures automatically"
    /// Its help.
    package static let downloadHelp = "Larger pictures, videos and files download when you open them."
    /// Clear Media Cache….
    package static let clearMediaCache = "Clear Media Cache…"
    /// Calls › Camera.
    package static let camera = "Camera"
    /// The default camera.
    package static let systemDefault = "System Default"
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
    /// Advanced › Input options.
    package static let inputOptions = "Input options"
    /// The Return key group's label.
    package static let returnKeyLabel = "When writing a message, press Return to"
    /// Send the message.
    package static let returnSends = "Send the message"
    /// Its help.
    package static let returnSendsHelp = "Shift-Return starts a new line."
    /// Start a new line.
    package static let returnNewLine = "Start a new line"
    /// Its help.
    package static let returnNewLineHelp = "Shift-Return sends."
    /// Format as you type.
    package static let formatAsYouType = "Format as you type"
    /// Its help.
    package static let formatAsYouTypeHelp = "Typing **bold**, _italic_, `code`, lists and quotes formats them as you type."
    /// Markdown headings.
    package static let markdownHeadings = "Markdown headings"
    /// Its help.
    package static let markdownHeadingsHelp = "Lines starting with # become headings. Off by default, because room names start with #."
    /// Developer.
    package static let developer = "Developer"
    /// Show View Source.
    package static let viewSource = "Show View Source in message menus"
    /// Its help.
    package static let viewSourceHelp = "Shows the event a message came from, for troubleshooting."
    /// Logs.
    package static let logs = "Logs"

    /// The download limit's items, in `SettingsLocalPanes.limits`' order.
    package static let limits = ["Never", "Up to 1 MB", "Up to 5 MB", "Up to 20 MB"]

    /// The media cache line.
    package static func mediaCache(_ use: MediaCacheUse) -> String {
        switch use {
        case .measuring: "Measuring the media cache…"
        case .measured(let bytes): "Downloaded media uses \(size(bytes)) on this Mac."
        case .unreadable: "Fabric couldn't read the media cache's size."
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

    /// The text size step's words for VoiceOver.
    package static func step(_ scale: TranscriptScale) -> String {
        let points = Int(scale.bodyPointSize)
        return scale == .standard ? "\(points) points, default" : "\(points) points"
    }
}

/// The app-wide panes' fixed choices.
nonisolated package enum SettingsLocalPanes {
    /// The download limits, in bytes, in the pop-up's order.
    package static let limits: [Int64] = [0, 1_048_576, 5_242_880, 20_971_520]
}

/// Settings › Appearance (3.24.9): text size with its example message, and the conversation list's density with its
/// example rows. No theme picker, colour mode or font menu.
struct AppearancePane: View {
    /// The app-wide rows.
    let model: SettingsLocalModel

    /// The pane.
    var body: some View {
        let values = model.values
        VStack(alignment: .leading, spacing: 0) {
            PrefsSection(LocalPaneCopy.textSize, description: LocalPaneCopy.textSizeDescription) {
                PrefsSliderRow(LocalPaneCopy.textSize, scale: binding(\.textScale), valueDescription: LocalPaneCopy.step)
                PrefsExampleCard(SettingsCopy.example) { ExampleMessage(scale: values.textScale) }
            }
            PrefsSectionDivider()
            PrefsSection(LocalPaneCopy.conversationList) {
                PrefsRadioGroup(
                    options: [PrefsRadioOption(LocalPaneCopy.compact), PrefsRadioOption(LocalPaneCopy.standard, help: LocalPaneCopy.standardHelp)],
                    selection: Binding(get: { values.density == .compact ? 0 : 1 }, set: { index in model.change { $0.density = index == 0 ? .compact : .standard } }))
                PrefsExampleCard(SettingsCopy.example) { ExampleListRows(density: values.density) }
            }
        }
    }

    /// A binding that writes `path` through the model.
    private func binding<Value>(_ path: WritableKeyPath<SettingsPreferenceValues, Value>) -> Binding<Value> {
        Binding(get: { model.values[keyPath: path] }, set: { value in model.change { $0[keyPath: path] = value } })
    }
}

/// Settings › Messages & Media (3.24.7): conversations, read receipts, link previews and media.
struct MessagesAndMediaPane: View {
    /// The app-wide rows.
    let model: SettingsLocalModel
    /// Whether every signed-in account is a guest: read receipts and link previews give way to the guest line.
    let everyAccountIsAGuest: Bool

    /// The pane.
    var body: some View {
        let values = model.values
        VStack(alignment: .leading, spacing: 0) {
            PrefsSection(LocalPaneCopy.conversations) {
                PrefsCheckboxRow(LocalPaneCopy.joinsAndLeaves, help: LocalPaneCopy.joinsAndLeavesHelp, isOn: binding(\.showJoinsAndLeaves))
            }
            PrefsSectionDivider()
            if everyAccountIsAGuest {
                PrefsText(LocalPaneCopy.guestLine, role: .prefsDescription, colour: .fixed(.metaText))
            } else {
                PrefsSection(LocalPaneCopy.readReceipts) {
                    PrefsCheckboxRow(LocalPaneCopy.sendReadReceipts, help: LocalPaneCopy.sendReadReceiptsHelp, isOn: binding(\.sendReadReceipts))
                }
                PrefsSectionDivider()
                PrefsSection(LocalPaneCopy.linkPreviews) {
                    PrefsCheckboxRow(LocalPaneCopy.showLinkPreviews, help: LocalPaneCopy.linkPreviewsHelp, isOn: binding(\.linkPreviews))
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
            }
        }
    }

    /// A binding that writes `path` through the model.
    private func binding(_ path: WritableKeyPath<SettingsPreferenceValues, Bool>) -> Binding<Bool> {
        Binding(get: { model.values[keyPath: path] }, set: { value in model.change { $0[keyPath: path] = value } })
    }
}

/// Settings › Calls (3.24.10): the camera of the next call and the capture permissions, read without asking.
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
                    label: LocalPaneCopy.camera, items: [LocalPaneCopy.systemDefault] + facts.cameras,
                    selection: Binding(
                        get: { model.values.camera.map { $0 + 1 } ?? 0 },
                        set: { index in model.change { $0.camera = index == 0 ? nil : index - 1 } }),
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

/// Settings › Advanced (3.24.12): input options, the developer toggle and Export Logs.
struct AdvancedPane: View {
    /// The app-wide rows.
    let model: SettingsLocalModel
    /// Export Logs….
    let logs: LogExportModel
    /// The save panel.
    let chooser: any FileChoosing

    /// The pane.
    var body: some View {
        let values = model.values
        VStack(alignment: .leading, spacing: 0) {
            PrefsSection(LocalPaneCopy.inputOptions) {
                PrefsRadioGroup(
                    LocalPaneCopy.returnKeyLabel,
                    options: [
                        PrefsRadioOption(LocalPaneCopy.returnSends, help: LocalPaneCopy.returnSendsHelp),
                        PrefsRadioOption(LocalPaneCopy.returnNewLine, help: LocalPaneCopy.returnNewLineHelp),
                    ],
                    selection: Binding(
                        get: { values.returnKey == .returnSends ? 0 : 1 },
                        set: { index in model.change { $0.returnKey = index == 0 ? .returnSends : .returnInsertsNewline } }))
                PrefsCheckboxRow(LocalPaneCopy.formatAsYouType, help: LocalPaneCopy.formatAsYouTypeHelp, isOn: binding(\.formatAsYouType))
                PrefsCheckboxRow(
                    LocalPaneCopy.markdownHeadings, help: LocalPaneCopy.markdownHeadingsHelp, isOn: binding(\.markdownHeadings),
                    placement: .dependent(parent: values.formatAsYouType ? .on : .off))
            }
            PrefsSectionDivider()
            PrefsSection(LocalPaneCopy.developer) {
                PrefsCheckboxRow(LocalPaneCopy.viewSource, help: LocalPaneCopy.viewSourceHelp, isOn: binding(\.showViewSource))
            }
            PrefsSectionDivider()
            PrefsSection(LocalPaneCopy.logs) {
                LogExportRows(model: logs, chooser: chooser)
            }
        }
    }

    /// A binding that writes `path` through the model.
    private func binding(_ path: WritableKeyPath<SettingsPreferenceValues, Bool>) -> Binding<Bool> {
        Binding(get: { model.values[keyPath: path] }, set: { value in model.change { $0[keyPath: path] = value } })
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
                nsImage: MonogramRenderer.image(
                    MonogramInitials.person(name: "Ava Chen", userID: Self.ava, side: Self.avatar, locale: .current), hue: MonogramPalette.hue(for: Self.ava),
                    side: Self.avatar)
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

/// The conversation list example (3.24.9): two C34 rows on the list pane's surface, the one place Settings shows the
/// theme's colour, in the chosen density.
struct ExampleListRows: View {
    /// The density.
    let density: ConversationListDensity
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The rows.
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            row(glyph: .number, name: "design-review", preview: "Ben: The tokens are in.", count: 2)
            row(glyph: nil, name: "Ben Ortiz", preview: "See you at the review.", count: nil)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(colour(.theme(.listWashOpaque))))
    }

    /// One row: the glyph or monogram, the name, a preview in the standard density, and the count.
    private func row(glyph: SymbolName?, name: String, preview: String, count: Int?) -> some View {
        HStack(alignment: density == .compact ? .center : .top, spacing: 8) {
            if let glyph {
                Image(nsImage: FabricSymbol.image(SymbolUse(glyph, 14)) ?? NSImage()).renderingMode(.template).foregroundStyle(colour(.theme(.listText)))
                    .frame(width: 20, height: 20).accessibilityHidden(true)
            } else {
                Image(
                    nsImage: MonogramRenderer.image(
                        MonogramInitials.person(name: name, userID: "@ben:matrix.example.net", side: 20, locale: .current),
                        hue: MonogramPalette.hue(for: "@ben:matrix.example.net"), side: 20)
                )
                .resizable().frame(width: 20, height: 20).clipShape(RoundedRectangle(cornerRadius: FabricMetric.avatarRadius(side: 20), style: .continuous))
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(Font(FabricFont.font(count == nil ? .listRow : .listRowUnread))).foregroundStyle(colour(.theme(count == nil ? .listText : .listTextUnread)))
                if density == .standard {
                    Text(preview).font(Font(FabricFont.font(.listRowSuffix))).foregroundStyle(colour(.theme(.listMeta)))
                }
            }
            Spacer(minLength: 4)
            if let count {
                Text("\(count)").font(Font(FabricFont.font(size: 12, weight: .bold, design: .standard))).foregroundStyle(colour(.theme(.listCountText)))
                    .padding(.horizontal, 6).frame(minWidth: 18, minHeight: 18).background(Capsule().fill(colour(.theme(.listCountPill))))
            }
        }
        .padding(.horizontal, 8).frame(minHeight: density == .compact ? 28 : 44)
        .accessibilityElement(children: .combine)
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: PaintRole) -> Color {
        Color(nsColor: FabricColor.color(role, contrast: contrast))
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
