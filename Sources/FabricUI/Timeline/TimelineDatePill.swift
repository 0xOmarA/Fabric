internal import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricSync
package import Foundation

/// Supplies the shared date pill with the transcript's measured design tokens.
enum TimelineDatePill {
    /// The date divider as measured in DESIGN SM41 and drawn in the transcript.
    static let metrics = DatePillMetrics(dividerHeight: FabricMetric[.dateDivider], pillHeight: MetricToken.dateDivider.numbers[1])

    /// A date pill using the shared font, symbol and colours of the transcript.
    static func makeView() -> DatePillView {
        DatePillView(
            metrics: metrics,
            font: FabricFont.font(.datePill),
            chevron: FabricSymbol.image(SymbolUse(.chevronDown, DatePillMetrics.chevronSide, .semibold))
        ) { appearance in
            let shadow = CardShadow.shadows(in: DesignAppearance(appearance)).first.map {
                DatePillShadow(offset: CGSize(width: 0, height: -$0.offsetY), blur: $0.blur, colour: $0.colour.color)
            }
            return DatePillPalette(
                ink: FabricColor.color(.bodyText), fill: FabricColor.color(.cardBackground),
                edge: FabricColor.color(.hairline), shadow: shadow,
                floatingFill: FabricColor.color(.floatingPillOpaque))
        }
    }
}


/// A date choice made in the transcript's native menu.
package enum DatePillJump {
    /// The first message from this calendar day onward.
    case day(Date)
    /// The first message the server can place in the conversation.
    case beginning
    /// The existing date sheet for the current conversation.
    case calendar
}

/// Turns the current transcript's capabilities into native date commands.
extension TimelineViewController {
    /// The menu from either of the transcript's date pills (DESIGN C45 and D51).
    package func datePillActions() -> [[DatePillAction]] {
        guard let model else { return [] }
        let latest = DatePillAction(L10n.menuJumpToLatest()) { [weak self, weak model] in
            guard let self, let model, self.model === model else { return }
            self.jumpToLatestRows(nil)
        }
        guard Self.offersDatePresets(in: model) else { return [[latest]] }
        let calendar = model.formatter.calendar
        let currentDay: Date
        if case .known(let stamp) = environment.today.today(),
            let day = calendar.date(from: DateComponents(year: stamp.year, month: stamp.month, day: stamp.day))
        {
            currentDay = day
        } else {
            currentDay = .now
        }
        let today = calendar.startOfDay(for: currentDay)
        let dates: [(String, Date?)] = [
            (L10n.timelineYesterday(), calendar.date(byAdding: .day, value: -1, to: today)),
            (L10n.timelineDateLastWeek(), calendar.date(byAdding: .weekOfYear, value: -1, to: today)),
            (L10n.timelineDateLastMonth(), calendar.date(byAdding: .month, value: -1, to: today)),
        ]
        let relative = dates.compactMap { title, day -> DatePillAction? in
            guard let day else { return nil }
            return dateAction(title, in: model, jump: .day(day))
        }
        let beginning = dateAction(L10n.timelineDateBeginning(), in: model, jump: .beginning)
        let choose = dateAction(L10n.timelineDateSpecificDay(), in: model, jump: .calendar)
        return [[latest], relative + [beginning], [choose]]
    }

    /// The date endpoint is available for a joined conversation, a supported server and a full account.
    static func offersDatePresets(in model: TimelineModel) -> Bool {
        model.thread == .main && model.roomCapabilities.current.membership == .joined
            && TimelineModel.offersJumpToDate(model.capabilities.current)
    }

    /// Rechecks room, account and connectivity after the menu has finished tracking.
    private func dateAction(_ title: String, in model: TimelineModel, jump: DatePillJump) -> DatePillAction {
        guard model.freshness != .offline else { return DatePillAction(title, run: nil) }
        return DatePillAction(title) { [weak self, weak model] in
            guard let self, let model, self.model === model,
                Self.offersDatePresets(in: model), model.freshness != .offline
            else { return }
            self.onDatePillJump(jump, model)
        }
    }
}
