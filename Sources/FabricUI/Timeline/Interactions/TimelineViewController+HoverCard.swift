package import AppKit
internal import FabricPresentation
internal import FabricRuntime

/// The hover card of a row's reaction pill or Add Reaction pill (DESIGN.md C49, owner report R5): asked for when the
/// pointer rests on the part, shown once 2.10's `tooltipDelay` has passed on the timeline's clock, in a tracked task, so a
/// test's manual clock decides when; withdrawn at once.
extension TimelineViewController {
    /// Shows `content` over `view` after the tooltip delay, or withdraws the card of `view` (nil).
    package func hoverCard(_ content: HoverCardContent?, over view: NSView) {
        guard let content else {
            HoverCard.shared.withdraw(for: view)
            return
        }
        guard let number = HoverCard.shared.request(content, for: view) else {
            return
        }
        let clock = environment.clock
        let deadline = clock.now().advanced(by: .milliseconds(TooltipDelay.milliseconds))
        tasks.spawn {
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            HoverCard.shared.showPending(number)
        }
    }
}
