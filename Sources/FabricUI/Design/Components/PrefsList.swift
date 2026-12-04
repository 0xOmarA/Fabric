internal import AppKit
@_spi(FabricRenderer) internal import FabricComponents
internal import FabricCore
internal import FabricNotify
internal import FabricPresentation
internal import SwiftUI

/// The items, actions and empty state of a Preferences list. Its section owns the rendered card.
struct PrefsList {
    /// The current items in display order.
    var items: [PrefsListItem]
    /// The empty or unavailable message.
    var empty: String
    /// Optional action below the list.
    var add: PrefsButton?
    /// An ongoing operation can keep the list visible while disabling its controls.
    var enabled = true
    /// Tracks the damaged file whose button has keyboard focus.
    var focusedFileChanged: ((String?) -> Void)?
}

/// Content and independent removal action for one stable item. Features cannot supply a row view.
struct PrefsListItem {
    /// The list presentations used in Preferences.
    enum Content {
        /// A plain text value.
        case text(String)
        /// A loading row with its own stable key.
        case placeholder(String)
        /// A blocked Matrix identity and its account's portrait source.
        case person(BlockedPerson, avatars: (any RoomAvatarImages)?)
        /// An account contact address, its type and optional discovery setting.
        case contact(String, kind: ContactKind?, findMe: FindMeFacts?, model: AccountFormModel)
        /// A conversation-specific notification setting.
        case notification(RoomRuleEntry, model: NotificationSettingsModel)
        /// Used space, portrait and recovery action for one account's store.
        case account(StorageAccountFigures, photo: MxcUri?, avatars: (any RoomAvatarImages)?, remeasure: () -> Void)
        /// A damaged file, its operation and its two available commands.
        case file(DamagedUIFile, progress: String?, recover: () -> Void, remove: () -> Void)
        /// An application access request and its selection action.
        case application(AgentAppRow, selected: Bool, choose: () -> Void)
    }

    /// A named removal control, with an optional visible verb instead of a remove glyph.
    struct Removal {
        /// Tooltip and VoiceOver name including the subject where appropriate.
        var label: String
        /// The independently clickable verb if it must be visible.
        var title: String?
        /// Acts on this item's subject.
        let perform: () -> Void
    }

    /// The source facts for this row.
    let content: Content
    /// The action belonging to this item.
    let removal: Removal?

    /// Declares one supported presentation.
    init(_ content: Content, removal: Removal? = nil) {
        self.content = content
        self.removal = removal
    }

    /// The identity the renderer preserves while the list changes.
    var id: String {
        switch content {
        case .text(let text), .placeholder(let text), .contact(let text, _, _, _): text
        case .person(let person, _): person.userId
        case .notification(let entry, _): entry.room.rawValue
        case .account(let figures, _, _, _): figures.account.key.rawValue
        case .file(let file, _, _, _): file.name
        case .application(let app, _, _): app.id
        }
    }
}

/// Mounts the list at its fitted size inside a Preferences section. Related feedback follows the card.
struct PrefsListSection<Trailing: View>: View {
    /// Section heading.
    let title: String
    /// Optional instructions before the list.
    let description: String?
    /// Absent while the section shows a standalone loading or error state.
    let list: PrefsList?
    /// Optional actions or status following the list.
    private let trailing: Trailing

    /// Creates the complete section in reading order.
    init(_ title: String, description: String? = nil, list: PrefsList?, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.description = description
        self.list = list
        self.trailing = trailing()
    }

    /// Places the card and its trailing controls under a shared heading.
    var body: some View {
        PrefsSection(title, description: description) {
            VStack(alignment: .leading, spacing: SettingsListCardMetrics.addGap) {
                if let list { PrefsListCard(list: list) }
                trailing
            }
        }
    }
}

/// The renderer for the closed set of Preferences list items.
private struct PrefsListCard: View {
    /// The section's list.
    let list: PrefsList
    /// Resolves the surface and action roles against the current contrast.
    @Environment(\.fabricContrast) private var contrast
    /// The focused damaged file and the operation that owns focus.
    @FocusState private var focusedButton: FileButton?

    /// Identifies an independent action on a damaged file.
    private enum FileButton: Hashable {
        /// Recover drafts from this file.
        case recover(String)
        /// Ask before removing this file.
        case remove(String)

        /// The subject for keyboard commands.
        var file: String {
            switch self { case .recover(let name), .remove(let name): name }
        }
    }

    /// The card owns edge insets, dividers, hit targets and the gap to its add action.
    var body: some View {
        VStack(alignment: .leading, spacing: SettingsListCardMetrics.addGap) {
            SettingsListCard(rows: list.items, id: \.id, colours: (colour(.cardBackground), colour(.hairline)),
                             placeholder: PrefsEmptyWell(list.empty), row: row, remove: { $0.removal.map(removeButton) })
            if let add = list.add {
                Button(add.title, action: add.action).buttonStyle(PrefsButtonStyle()).firstClick(add.reach).accessibilityLabel(add.title)
            }
        }
        .frame(maxWidth: PreferencesRows.measure, alignment: .leading)
        .disabled(!list.enabled)
        .onChange(of: focusedButton) { _, button in list.focusedFileChanged?(button?.file) }
        .onDisappear { list.focusedFileChanged?(nil) }
    }

    /// Projects content at the width the shared card reserves for it.
    @ViewBuilder private func row(_ item: PrefsListItem) -> some View {
        switch item.content {
        case .text(let text):
            PrefsText(text, role: .prefsBody, colour: .fixed(.bodyText))
        case .placeholder:
            FormRowPlaceholder(ink: colour(.skeleton)).accessibilityHidden(true)
        case .person(let person, let avatars):
            BlockedRow(person: person, avatars: avatars)
        case .contact(let address, let kind, let findMe, let model):
            FindMeAddressRow(model: model, address: address, kind: kind, findMe: findMe)
        case .notification(let entry, let model):
            VStack(alignment: .leading, spacing: FormSectionMetrics.switchHelpGap) {
                ExceptionRow(entry: entry) { model.apply(.rule(.room(entry.room, $0))) }.disabled(model.state.pending != nil)
                NotificationSettingFeedback(model: model, place: .room(entry.room))
            }
        case .account(let figures, let photo, let avatars, let remeasure):
            StorageAccountRow(figures: figures, remeasure: remeasure, photo: photo, avatars: avatars)
        case .file(let file, let progress, let recover, let remove):
            damagedFile(file, progress: progress, recover: recover, remove: remove)
        case .application(let app, let selected, let choose):
            AuthorizedAppSettingsRow(app: app, chosen: selected, choose: choose)
        }
    }

    /// The native-style removal action, distinct from any controls in the row.
    private func removeButton(_ removal: PrefsListItem.Removal) -> some View {
        Button(action: removal.perform) {
            if let title = removal.title {
                PrefsText(title, role: .prefsBody, colour: .fixed(.bodyText)).fixedSize()
            } else {
                SettingsListRemoveMark(image: FabricSymbol.image(SymbolUse(.xmark, SettingsListCardMetrics.removeGlyph)), ink: colour(.quietIconGlyph))
            }
        }
        .buttonStyle(PrefsPlainButtonStyle()).help(removal.label).accessibilityLabel(removal.label)
    }

    /// Resolved semantic colour in this card's appearance.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }

    /// Keeps file information and independent recovery actions associated while the list reorders.
    private func damagedFile(_ file: DamagedUIFile, progress: String?, recover: @escaping () -> Void, remove: @escaping () -> Void) -> some View {
        FormStatusAction(placement: .trailingWhenFits, action: fileActions(file, progress: progress, recover: recover, remove: remove)) {
            fileLabel(file)
        }
    }

    /// The filename and size stay readable when the actions move below them.
    private func fileLabel(_ file: DamagedUIFile) -> some View {
        HStack(spacing: SettingsListCardMetrics.inlineGap) {
            PrefsText(file.name, role: .prefsBody, colour: .fixed(.bodyText))
            PrefsText(StorageCopy.size(file), role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
        }
    }

    /// Shows the in-flight operation for the file, or its available actions.
    private func fileActions(_ file: DamagedUIFile, progress: String?, recover: @escaping () -> Void, remove: @escaping () -> Void) -> some View {
        HStack(spacing: SettingsListCardMetrics.inlineGap) {
            if let progress {
                SlackSpinner()
                PrefsText(progress, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            } else {
                Button(StorageCopy.recover, action: recover).buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(StorageCopy.recover)
                    .focused($focusedButton, equals: .recover(file.name))
                Button(StorageCopy.remove, action: remove).buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(StorageCopy.remove)
                    .focused($focusedButton, equals: .remove(file.name))
            }
        }
    }
}
