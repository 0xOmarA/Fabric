package import AppKit
package import FabricComponents
internal import FabricCore
package import FabricPlatform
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
            chevron: SlackComposerGlyph.caretDown.image(side: DatePillMetrics.chevronSide)
        ) { appearance in
            let shadow = CardShadow.shadows(in: DesignAppearance(appearance)).first.map {
                DatePillShadow(offset: CGSize(width: 0, height: -$0.offsetY), blur: $0.blur, colour: $0.colour.color)
            }
            return DatePillPalette(
                ink: FabricColor.color(.datePillText), fill: FabricColor.color(.cardBackground),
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
    /// Shows a date pill's menu as Slack's menu card under the pill, and says when it closed.
    static let cardMenuPresenter: (NSMenu, CGPoint, NSView, @escaping () -> Void) -> Void = { menu, point, view, closed in
        if MenuCard.show(menu, from: view, placement: .at(view.convert(point, to: nil)), onClose: { _ in closed() }) == nil {
            closed()
        }
    }

    /// The menu from either of the transcript's date pills (DESIGN C45 and D51), in Slack's words and order: a "Jump to…"
    /// heading over Today, Yesterday, Last week, Last month and The very beginning; then Jump to a specific date; then
    /// Fabric's Jump to latest.
    package func datePillActions() -> [[DatePillAction]] {
        guard let model else { return [] }
        let heading = DatePillAction(L10n.timelineDateJumpHeading(), identifier: MenuCard.heading, run: nil)
        let latest = DatePillAction(L10n.timelineDateLatest()) { [weak self, weak model] in
            guard let self, let model, self.model === model else { return }
            self.jumpToLatestRows(nil)
        }
        guard Self.offersDatePresets(in: model) else { return [[heading, latest]] }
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
            (L10n.timelineToday(), today),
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
        return [[heading] + relative + [beginning], [choose], [latest]]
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

/// What the in-app driver reads of a date pill as it is drawn (`SuiteRows`), the sticky one over the list and each
/// divider's own: its words and their frame, its opacity and whether a layer animation runs on it, so a real-window row
/// can tell that every date is whole and at rest in the frame a conversation changes (DECISIONS "Motion"). It carries no
/// room and no event, so no reader of a conversation's rows takes it for one.
extension DatePillView: SuiteDrawnRow {
    /// A pill draws no message body.
    package var suiteBodyView: NSView? {
        nil
    }

    /// The pill as drawn now; nil while it shows no date.
    package var suiteRowState: SuiteRowState? {
        guard let pill = presentation.pill else {
            return nil
        }
        /// The opacity the pill is drawn with: its own and its layer's.
        let opacity = Double(alphaValue) * Double(layer?.opacity ?? 1)
        /// Whether a layer animation (a fade or a move) runs on it now.
        let animating = !(layer?.animationKeys() ?? []).isEmpty
        let frame = convert(pill.frame, to: nil)
        return SuiteRowState(
            view: "\(ObjectIdentifier(self))", configurations: 0, label: pill.label, kind: "datePill", textDrawn: true,
            lines: [SuiteDrawnPart(name: pill.label, frame: convert(pill.labelFrame, to: nil))],
            parts: [
                SuiteDrawnPart(name: "pill", frame: frame), SuiteDrawnPart(name: "opacity \(Int((opacity * 100).rounded()))%", frame: frame),
            ] + (animating ? [SuiteDrawnPart(name: "animating", frame: frame)] : []))
    }
}

/// What the in-app driver reads of a conversation row in the list (`SuiteRows`): whether it draws selected (the held
/// look included) and the conversation, as parts, so a real-window row can tell that the list's selection and the
/// conversation shown change in the same frame (DECISIONS "Motion" rule 4). Its label is empty and it carries no room
/// field, so no reader of a conversation's rows, by label or by room, takes it for one.
extension RoomListRowView: SuiteDrawnRow {
    /// A list row draws no message body.
    package var suiteBodyView: NSView? {
        nil
    }

    /// The row as drawn now; nil while it stands for no conversation.
    package var suiteRowState: SuiteRowState? {
        guard let item else {
            return nil
        }
        let frame = convert(bounds, to: nil)
        return SuiteRowState(
            view: "\(ObjectIdentifier(self))", configurations: 0, label: "", kind: "listRow", textDrawn: false,
            marks: isSelected ? [SuiteDrawnPart(name: "selected", frame: frame)] : [],
            parts: [SuiteDrawnPart(name: "conversation \(item.id.rawValue)", frame: frame)])
    }
}
