internal import FabricComponents
internal import FabricStrings
package import FabricCore
package import FabricPresentation
package import Foundation
package import SwiftUI

/// The words of Settings › Sync and of the window's sync status.
nonisolated package enum SyncPageCopy {
    /// The pane's name in the list.
    package static var pane: String { L10n.settingsPaneSync() }
    /// The section's title.
    package static let section = "Message history"
    /// What the sync does, under the title.
    package static let description =
        "Search includes messages already stored on this Mac."
    /// The line while the first overview is read.
    package static let reading = "Reading the sync's progress…"
    /// Try Again on every failed row at once.
    package static var retryAll: String { L10n.syncRetryFailed() }

    /// The overall line: while work is left, the share of the messages on this Mac and, in a sentence of its own, how
    /// many conversations are complete, each saying what it counts (A126: "76% · 25 of 68 conversations complete" read
    /// as one number contradicting the other); once everything is here, how much is here.
    package static func overall(_ overview: SyncPageOverview) -> String {
        let counts = overview.counts
        let total = counts.total
        if overview.activity == .off {
            return "This copy of Fabric doesn't download history."
        }
        if total == 0 {
            return "There's no conversation to download yet."
        }
        let messages = overview.conversations.reduce(0) { $0 + $1.messagesOnDevice }
        if overview.allDone {
            return "Search includes all downloaded history: \(number(total)) \(total == 1 ? "conversation" : "conversations"), \(number(messages)) \(messages == 1 ? "message" : "messages")."
        }
        let complete = "\(number(counts.done)) of \(number(total)) \(total == 1 ? "conversation is" : "conversations are") complete"
        let share = "\(overview.percent)% of your messages are on this Mac. \(complete)."
        switch overview.activity {
        case .running:
            return "Downloading message history. \(share)"
        case .paused(.offline):
            return "Paused: no connection to the server. \(share) Fabric continues when the connection is back."
        case .paused(.limitedConnection):
            return "Older messages wait for another connection: this one is limited. \(share)"
        case .paused(.lowPowerMode):
            return "Paused while Low Power Mode is on. \(share)"
        case .paused(.lowBattery):
            return "Paused while the battery is low. \(share)"
        case .paused(.diskAlmostFull):
            return "Paused: this Mac's disk is almost full. \(share)"
        case .waitingToRetry:
            return "\(share) Fabric tries the failed conversations again by itself."
        case .complete:
            let failed = counts.failed == 1 ? "One couldn't be downloaded." : "\(number(counts.failed)) couldn't be downloaded."
            return "\(number(counts.done)) of \(number(total)) conversations are complete. \(failed)"
        case .off:
            return ""
        }
    }

    /// The disclosure over the complete conversations' list.
    package static func showComplete(_ count: Int) -> String {
        "Show complete conversations (\(number(count)))"
    }

    /// The disclosure's word while the list shows.
    package static let hideComplete = "Hide complete conversations"

    /// A group's heading with its count.
    package static func group(_ group: SyncPageGroup, count: Int) -> String {
        let name =
            switch group {
            case .failed: "Failed"
            case .inProgress: "In progress"
            case .notStarted: "Waiting"
            case .done: "Complete"
            }
        return "\(name) (\(number(count)))"
    }

    /// A row's trailing status.
    package static func status(_ conversation: SyncPageConversation) -> String {
        switch conversation.state {
        case .done: "Complete"
        case .notStarted: "Waiting"
        case .failed: "Failed"
        case .inProgress where SyncPageGroup(conversation.state) == .notStarted: "Waiting"
        case .inProgress: "\(conversation.percent)%"
        }
    }

    /// A row's detail: how much is on this Mac and, with an estimate, about how much is left; without one, how far back
    /// the history on this Mac reaches and that its percentage is that span's share of the conversation's time (N28M-8:
    /// rows of 251 messages each read 56%, 70% and 73% with nothing saying why, and all 'back to November 29' when the
    /// history began that day): a reach within today names its time of day.
    package static func detail(
        _ conversation: SyncPageConversation, now: Date = Date(), locale: Locale = .autoupdatingCurrent, calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        let here = "\(number(conversation.messagesOnDevice)) \(conversation.messagesOnDevice == 1 ? "message" : "messages") on this Mac"
        if let left = conversation.estimatedRemaining, left > 0 {
            return "\(here), about \(number(left)) left."
        }
        if case .inProgress = conversation.state, let back = conversation.coveredBack {
            return "\(here), back to \(reach(back, now: now, locale: locale, calendar: calendar)): \(conversation.percent)% of the conversation's time."
        }
        return "\(here)."
    }

    /// How far back a history reaches: the time of day for today ("9:40 AM today"), otherwise the day.
    static func reach(_ date: Date, now: Date, locale: Locale, calendar: Calendar) -> String {
        guard calendar.isDate(date, inSameDayAs: now) else {
            return day(date, now: now, locale: locale, calendar: calendar)
        }
        let time = date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute())
        return "\(time) today"
    }

    /// `date` as a day ("November 3"), with its year when it is not this year's.
    static func day(_ date: Date, now: Date, locale: Locale, calendar: Calendar) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.wide).day()
        if calendar.component(.year, from: date) != calendar.component(.year, from: now) {
            style = style.year()
        }
        return date.formatted(style)
    }

    /// Why a conversation's last attempts failed.
    package static func failure(_ failure: SyncPageFailure) -> String {
        switch failure {
        case .refused: "The server refused to send this history."
        case .serverGaveNothing: "The server sent no older messages."
        case .connection: "Fabric couldn't reach the server."
        case .serverProblem: "The server had a problem sending this history."
        case .storage: "Fabric couldn't store this history on this Mac."
        }
    }

    /// The window's status while the sync runs or waits.
    package static func windowStatus(_ overview: SyncPageOverview) -> String {
        switch overview.activity {
        case .paused: "History sync paused \(overview.percent)%"
        case .running, .waitingToRetry, .complete, .off: "Syncing history \(overview.percent)%"
        }
    }

    /// A count in the person's grouping ("1,234").
    static func number(_ value: Int) -> String {
        value.formatted(.number)
    }
}

/// Settings › Sync: what the history sync of the chosen account is doing, then every conversation in groups (failed,
/// in progress, not started, done), each with its state; a failed one says why with Try Again beside it, and two or
/// more failed ones offer Try All Again. Built from the Settings rows and the library's progress row and meter.
struct SyncPane: View {
    /// The chosen account's sync.
    let watch: SyncPageWatch
    /// The Account pop-up with two or more accounts.
    let accountPicker: AnyView?

    /// The pane.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let accountPicker {
                accountPicker.padding(.bottom, 16)
            }
            PrefsSection(SyncPageCopy.section, description: SyncPageCopy.description) {
                if let overview = watch.overview {
                    SyncOverviewRows(overview: overview, retry: watch.retry)
                } else {
                    PrefsText(SyncPageCopy.reading, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                }
            }
        }
    }
}

/// The overall line with its meter, then the groups that need something (failed, in progress, waiting); the complete
/// conversations are folded behind "Show complete conversations (n)". Try All Again sits beside the Failed heading when
/// two or more failed.
package struct SyncOverviewRows: View {
    /// The overview.
    let overview: SyncPageOverview
    /// Try Again for the rooms given.
    let retry: ([RoomId]) -> Void
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast
    /// Whether the complete conversations are listed: folded until the person asks, so a finished page is its summary
    /// and the conversations that still need something.
    @State private var showsComplete: Bool

    /// The gap between the overall part and the first group, and between groups.
    static let groupGap = FabricMetric[.space20]
    /// The gap between a group's heading and its first row.
    static let headingGap = FabricMetric[.space6]
    /// The gap between the overall line, its meter and Try All Again.
    static let overallGap = FabricMetric[.space8]

    /// Rows of `overview`; Try Again calls `retry`; the complete conversations start listed when `showsComplete`.
    package init(overview: SyncPageOverview, retry: @escaping ([RoomId]) -> Void, showsComplete: Bool = false) {
        self.overview = overview
        self.retry = retry
        _showsComplete = State(initialValue: showsComplete)
    }

    /// The rows.
    package var body: some View {
        VStack(alignment: .leading, spacing: Self.groupGap) {
            VStack(alignment: .leading, spacing: Self.overallGap) {
                PrefsText(SyncPageCopy.overall(overview), role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                if !overview.allDone, overview.activity != .off {
                    ProgressMeter(
                        fraction: overview.fraction, height: ProgressMeterMetrics.pageHeight, track: colour(.hairline), fill: colour(.accent),
                        label: SyncPageCopy.section)
                }
            }
            ForEach(SyncPageGroup.allCases, id: \.self) { group in
                let members = overview.conversations.filter { SyncPageGroup($0.state) == group }
                if group == .done, !members.isEmpty {
                    VStack(alignment: .leading, spacing: Self.headingGap) {
                        PrefsQuietLink(showsComplete ? SyncPageCopy.hideComplete : SyncPageCopy.showComplete(members.count)) {
                            showsComplete.toggle()
                        }
                        if showsComplete {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(members) { conversation in
                                    SyncConversationRow(conversation: conversation) { retry([conversation.room]) }
                                }
                            }
                        }
                    }
                } else if !members.isEmpty {
                    VStack(alignment: .leading, spacing: Self.headingGap) {
                        HStack(alignment: .center, spacing: Self.overallGap) {
                            PrefsText(SyncPageCopy.group(group, count: members.count), role: .prefsLabel, colour: .fixed(.bodyText))
                                .accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 0)
                            if group == .failed {
                                let rooms = members.map(\.room)
                                PrefsButtonRow([PrefsButton(SyncPageCopy.retryAll) { retry(rooms) }])
                            }
                        }
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(members) { conversation in
                                SyncConversationRow(conversation: conversation) { retry([conversation.room]) }
                            }
                        }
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

/// One conversation: its name and status (its share while in progress) on the first line; how much is on this Mac while
/// it is in progress; the reason and Try Again when it failed. No row draws a bar: the page's one bar is the overall line's.
struct SyncConversationRow: View {
    /// The conversation.
    let conversation: SyncPageConversation
    /// Try Again for it.
    let retry: () -> Void

    /// The row.
    var body: some View {
        let failure: SyncPageFailure? = if case .failed(let reason) = conversation.state { reason } else { nil }
        let inProgress = SyncPageGroup(conversation.state) == .inProgress
        ProgressListRow(
            title: {
                PrefsText(conversation.name, role: .prefsBody, colour: .fixed(.bodyText))
                    .lineLimit(1).truncationMode(.tail)
                    .help(conversation.name).accessibilityLabel(conversation.name)
            },
            status: {
                PrefsText(SyncPageCopy.status(conversation), role: .prefsHelp, colour: .fixed(failure == nil ? .metaText : .failure))
            },
            // One bar for the whole page, none per row (A126): a row's share is its status.
            meter: nil as (() -> EmptyView)?,
            detail: detail(failure: failure, inProgress: inProgress),
            action: nil as (() -> EmptyView)?
        )
    }

    /// How much is on this Mac while in progress; the reason with Try Again when failed; nothing otherwise.
    private func detail(failure: SyncPageFailure?, inProgress: Bool) -> (() -> AnyView)? {
        if let failure {
            let sentence = SyncPageCopy.failure(failure)
            let retry = retry
            return { AnyView(PrefsErrorLine(sentence, retry: retry)) }
        }
        guard inProgress else {
            return nil
        }
        let sentence = SyncPageCopy.detail(conversation)
        return { AnyView(PrefsText(sentence, role: .prefsCaption, colour: .fixed(.metaText))) }
    }
}

extension SettingsPaneViews {
    /// Sync, for the chosen account, headed by the Account pop-up with two or more accounts.
    package static func sync(_ watch: SyncPageWatch, settings: SettingsModel) -> AnyView {
        AnyView(SyncPane(watch: watch, accountPicker: settings.showsAccountPopUp ? AnyView(SettingsAccountPopUp(model: settings)) : nil))
    }
}

extension HealthLine {
    /// The footer line of the history sync while conversations are left (running or paused): one line, "Syncing
    /// history 42%", whose words are the link to Settings › Sync (A128: a line and a separate Open Settings… took two);
    /// none once every conversation is done, before the first overview, or in a copy whose sync is off. It is pinned:
    /// the footer never folds a running sync's share.
    package static func historySync(_ overview: SyncPageOverview?) -> HealthLine? {
        guard let overview, overview.showsWindowStatus else {
            return nil
        }
        let words = SyncPageCopy.windowStatus(overview)
        let help: String? = switch overview.activity {
        case .paused(.offline): L10n.syncPauseOffline()
        case .paused(.limitedConnection): L10n.syncPauseConnection()
        case .paused(.lowPowerMode): L10n.syncPausePower()
        case .paused(.lowBattery): L10n.syncPauseBattery()
        case .paused(.diskAlmostFull): L10n.syncPauseDisk()
        default: nil
        }
        return HealthLine(glyph: .syncing, text: words, button: (words, .fix(.showSettings(.sync))), pinned: true, help: help)
    }

    /// The footer's lines with the history sync's after them while conversations are left; its line is pinned, so the
    /// footer shows it whole after anything that needs the person now and folds the reminders (`footerRows(_:limit:)`).
    package static func withHistorySync(_ lines: [HealthLine], _ overview: SyncPageOverview?) -> [HealthLine] {
        lines + [historySync(overview)].compactMap { $0 }
    }
}
