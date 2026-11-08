internal import FabricE2EE
package import FabricPresentation
package import SwiftUI

/// What the encryption card's slots show (DESIGN.md 3.24.6, 3.14.11, 3.14.12): the This Mac, Recovery and Key backup
/// rows, each absent (nil) for a guest, whose slots report nothing and take no space; Message keys always stays.
nonisolated package struct SecurityEncryptionContent: Sendable, Equatable {
    /// The This Mac row, or nil when the slot reports nothing.
    package let thisMac: ThisMacRowContent?
    /// The Recovery row's key storage line, or nil when the slot reports nothing.
    package let recovery: KeyStorageLine?
    /// The Key backup row, or nil when the slot reports nothing.
    package let keyBackup: KeyBackupRowContent?

    /// The card's content from its rows.
    package init(thisMac: ThisMacRowContent?, recovery: KeyStorageLine?, keyBackup: KeyBackupRowContent?) {
        self.thisMac = thisMac
        self.recovery = recovery
        self.keyBackup = keyBackup
    }

    /// The card's rows for `overview` (nil while the first read runs); without a full account the This Mac, Recovery and
    /// Key backup slots report nothing (3.24.6, guests have no secret storage or `room_keys`). The Recovery row is read
    /// beside the This Mac row (`KeyStorageLine.init(_:beside:verifiers:)`): Enter Recovery Key… and Verify This Mac… show
    /// once, Verify This Mac… only when a device can verify this Mac, and a backup that only looks untrusted because this
    /// Mac is not verified yet offers no repair and no reset. The Key backup row reads the stored choice with who made it.
    package init(_ overview: SecurityOverview?, fullAccount: Bool) {
        guard fullAccount else {
            self.init(thisMac: nil, recovery: nil, keyBackup: nil)
            return
        }
        guard let overview else {
            self.init(
                thisMac: ThisMacRowContent(.loading), recovery: KeyStorageLine(.loading), keyBackup: KeyBackupRowContent(choice: .unset, activity: .notBackingUp))
            return
        }
        self.init(
            thisMac: ThisMacRowContent(overview.identity), recovery: KeyStorageLine(overview.keyStorage, beside: overview.identity, verifiers: overview.verifiers),
            keyBackup: KeyBackupRowContent(choice: overview.backup.choice, activity: overview.backup.activity))
    }
}

/// What a control of the encryption card asks for; the pane that hosts the card carries it out.
nonisolated package enum SecuritySlotAction: Sendable, Equatable {
    /// The This Mac row's button or link.
    case thisMac(ThisMacAction)
    /// The key storage verdict's fix.
    case repair(KeyStorageFix)
    /// The Recovery row's quiet link.
    case recoveryLink(KeyStorageLink)
    /// The Key backup checkbox was set to the value.
    case setKeyBackup(Bool)
    /// Export Keys….
    case exportKeys
    /// Import Keys….
    case importKeys
}

/// Settings › Privacy & Security's encryption section (3.24.6): one list card as wide as the measure with This Mac,
/// Recovery, Key backup and Message keys separated by hairlines, in the row anatomy 3.24.6 gives (14 pt above and below,
/// 16 pt at the sides, the title in `prefsLabel`, 4 pt, the slot's view). It is content: no glass, no shadow. While an
/// operation runs, or a destructive one waits for its confirmation, every control waits (the model would ignore what
/// they start), and the running row shows a small spinner after its line.
///
/// The card stands in for W14.9's slot card until the Settings window hosts these slot views itself; the slot views are
/// the parts W14.9's card places (`ThisMacSlot`, `RecoverySlot`, `KeyBackupSlot`, `MessageKeysSlot`).
///
/// ```swift
/// SecurityEncryptionCard(content: content, running: nil, locked: actions.isBusy) { action in perform(action) }
/// ```
package struct SecurityEncryptionCard: View {
    /// The rows' content.
    let content: SecurityEncryptionContent
    /// The row whose operation runs, if any.
    let running: SecuritySlot?
    /// Whether every control waits: an action runs or waits for its confirmation.
    let locked: Bool
    /// Carries a control's request out.
    let perform: (SecuritySlotAction) -> Void
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// A card over `content`, its controls waiting while `locked` or while a row's operation runs.
    package init(content: SecurityEncryptionContent, running: SecuritySlot?, locked: Bool = false, perform: @escaping (SecuritySlotAction) -> Void) {
        self.content = content
        self.running = running
        self.locked = locked || running != nil
        self.perform = perform
    }

    /// The card's padding above and below a row (3.24.6).
    package static let rowVerticalPadding: CGFloat = 14
    /// The card's padding at a row's sides (3.24.6).
    package static let rowSidePadding: CGFloat = 16

    /// The card.
    package var body: some View {
        let rows = presentRows
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element) { index, slot in
                row(slot)
                if index < rows.count - 1 {
                    Rectangle().fill(colour(.hairline)).frame(height: 1)
                }
            }
        }
        .frame(maxWidth: PreferencesRows.measure)
        .background(colour(.cardBackground))
        .clipShape(RoundedRectangle(cornerRadius: FabricMetric[.bannerRadius], style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FabricMetric[.bannerRadius], style: .continuous).strokeBorder(colour(.hairline), lineWidth: 1))
        .disabled(locked)
        .accessibilityElement(children: .contain)
    }

    /// The slots that report something, in the card's order.
    private var presentRows: [SecuritySlot] {
        var rows: [SecuritySlot] = []
        if content.thisMac != nil { rows.append(.thisMac) }
        if content.recovery != nil { rows.append(.recovery) }
        if content.keyBackup != nil { rows.append(.keyBackup) }
        rows.append(.messageKeys)
        return rows
    }

    /// One row in 3.24.6's anatomy.
    @ViewBuilder private func row(_ slot: SecuritySlot) -> some View {
        let busy = running == slot
        VStack(alignment: .leading, spacing: 4) {
            switch slot {
            case .thisMac:
                PrefsText(SecurityRowCopy.thisMacTitle, role: .prefsLabel, colour: .fixed(.bodyText))
                if let row = content.thisMac { ThisMacSlot(row: row, busy: busy, perform: perform) }
            case .recovery:
                PrefsText(SecurityRowCopy.recoveryTitle, role: .prefsLabel, colour: .fixed(.bodyText))
                if let line = content.recovery { RecoverySlot(line: line, busy: busy, perform: perform) }
            case .keyBackup:
                PrefsText(SecurityRowCopy.keyBackupTitle, role: .prefsLabel, colour: .fixed(.bodyText))
                if let row = content.keyBackup { KeyBackupSlot(row: row, busy: busy, perform: perform) }
            case .messageKeys:
                MessageKeysSlot(busy: busy, perform: perform)
            }
        }
        .padding(.vertical, Self.rowVerticalPadding).padding(.horizontal, Self.rowSidePadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

/// A slot of the encryption card.
nonisolated package enum SecuritySlot: Sendable, Hashable {
    /// This Mac.
    case thisMac
    /// Recovery.
    case recovery
    /// Key backup.
    case keyBackup
    /// Message keys.
    case messageKeys
}

/// The This Mac slot (3.14.11, 3.24.6): the status line, the state's button trailing, and its quiet links after it
/// (Enter Recovery Key…, Reset Identity…).
package struct ThisMacSlot: View {
    /// The row.
    let row: ThisMacRowContent
    /// Whether its operation runs.
    let busy: Bool
    /// Carries a control's request out.
    let perform: (SecuritySlotAction) -> Void

    /// The slot for `row`.
    package init(row: ThisMacRowContent, busy: Bool, perform: @escaping (SecuritySlotAction) -> Void) {
        self.row = row
        self.busy = busy
        self.perform = perform
    }

    /// The slot.
    package var body: some View {
        SecurityStatusLine(
            sentence: row.sentence, busy: busy || row.isLoading,
            button: row.button.map { action in SlotControl(action.title) { perform(.thisMac(action)) } },
            links: row.links.map { action in SlotControl(action.title) { perform(.thisMac(action)) } }
        )
        .disabled(row.isLoading)
    }
}

/// The Recovery slot (3.14.12): the key storage line, the verdict's fix trailing, and its quiet link: Reset Key Backup…
/// for the two backup verdicts, Enter Recovery Key… when recovery is set up.
package struct RecoverySlot: View {
    /// The line.
    let line: KeyStorageLine
    /// Whether its operation runs.
    let busy: Bool
    /// Carries a control's request out.
    let perform: (SecuritySlotAction) -> Void

    /// The slot for `line`.
    package init(line: KeyStorageLine, busy: Bool, perform: @escaping (SecuritySlotAction) -> Void) {
        self.line = line
        self.busy = busy
        self.perform = perform
    }

    /// The slot.
    package var body: some View {
        SecurityStatusLine(
            sentence: line.sentence, busy: busy || line.isLoading,
            button: line.fix.map { fix in SlotControl(fix.title) { perform(.repair(fix)) } },
            links: line.link.map { link in [SlotControl(link.title) { perform(.recoveryLink(link)) }] } ?? []
        )
        .disabled(line.isLoading)
    }
}

/// The Key backup slot (3.14.12): "Back up message keys" with its help line in `prefsDescription`, indented to the
/// checkbox's title; a small spinner after the title while an operation runs. The row adds no warning or button: the
/// key storage line carries the problem and its fix.
package struct KeyBackupSlot: View {
    /// The row.
    let row: KeyBackupRowContent
    /// Whether its operation runs.
    let busy: Bool
    /// Carries a control's request out.
    let perform: (SecuritySlotAction) -> Void

    /// The slot for `row`.
    package init(row: KeyBackupRowContent, busy: Bool, perform: @escaping (SecuritySlotAction) -> Void) {
        self.row = row
        self.busy = busy
        self.perform = perform
    }

    /// The slot.
    package var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Toggle(isOn: Binding(get: { row.isChecked }, set: { perform(.setKeyBackup($0)) })) {
                    PrefsText(KeyBackupRowContent.title, role: .prefsBody, colour: .fixed(.bodyText))
                }
                .toggleStyle(.checkbox)
                if busy {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                }
            }
            PrefsText(row.help, role: .prefsDescription, colour: .fixed(.metaText)).padding(.leading, 20)
        }
        .padding(.top, 2)
    }
}

/// The Message keys slot (3.24.6): the title leading and Export Keys… and Import Keys… trailing on its line, each
/// opening its passphrase sheet (`end_to_end_encryption.md` "Key exports").
package struct MessageKeysSlot: View {
    /// Whether its operation runs.
    let busy: Bool
    /// Carries a control's request out.
    let perform: (SecuritySlotAction) -> Void

    /// The slot.
    package init(busy: Bool, perform: @escaping (SecuritySlotAction) -> Void) {
        self.busy = busy
        self.perform = perform
    }

    /// The slot.
    package var body: some View {
        HStack(spacing: 8) {
            PrefsText(SecurityRowCopy.messageKeysTitle, role: .prefsLabel, colour: .fixed(.bodyText))
            if busy {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
            Spacer(minLength: 12)
            Button(SecurityRowCopy.exportKeys) { perform(.exportKeys) }.controlSize(.regular).accessibilityLabel(SecurityRowCopy.exportKeys)
            Button(SecurityRowCopy.importKeys) { perform(.importKeys) }.controlSize(.regular).accessibilityLabel(SecurityRowCopy.importKeys)
        }
    }
}

/// A slot's button or quiet link: its title and action.
struct SlotControl {
    /// The title.
    let title: String
    /// The action.
    let action: () -> Void

    /// A control titled `title`.
    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }
}

/// A slot's status line (3.24.6): one sentence in `prefsDescription`, a small spinner after it while an operation runs,
/// at most one push button at `.regular` size trailing on the line and quiet links after it; controls that do not fit
/// beside the line move under it, at the leading edge. VoiceOver reads the line, then the button with the line as its
/// hint, then each link with the link role.
struct SecurityStatusLine: View {
    /// The sentence.
    let sentence: String
    /// Whether to show the spinner.
    let busy: Bool
    /// The push button.
    let button: SlotControl?
    /// The quiet links, in Tab order.
    let links: [SlotControl]

    /// The line's height: a regular push button's, so a sentence sits at the same place whether or not its row has a
    /// button.
    static let lineHeight: CGFloat = 24

    /// The line.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                text.fixedSize()
                Spacer(minLength: 12)
                controls
            }
            .frame(minHeight: Self.lineHeight)
            VStack(alignment: .leading, spacing: 8) {
                text
                if button != nil || !links.isEmpty {
                    HStack(spacing: 12) { controls }
                }
            }
        }
    }

    /// The sentence and the spinner.
    private var text: some View {
        HStack(spacing: 6) {
            PrefsText(sentence, role: .prefsDescription, colour: .fixed(.metaText))
            if busy {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
        }
    }

    /// The button, then the links.
    @ViewBuilder private var controls: some View {
        if let button {
            Button(button.title, action: button.action).controlSize(.regular).accessibilityLabel(button.title).accessibilityHint(sentence)
        }
        ForEach(links, id: \.title) { link in
            PrefsQuietLink(link.title, action: link.action).fixedSize()
        }
    }
}
