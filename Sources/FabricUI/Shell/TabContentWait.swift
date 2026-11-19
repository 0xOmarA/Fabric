/// Content a header tab shows in place of the conversation's messages (Threads, Pins, Files; DESIGN.md 3.7.3) that shows
/// nothing while its first read has not ended and the loading wait has not passed (C38: nothing for 150 ms, then
/// skeletons). The pane keeps the messages on screen until it shows something, then swaps them in the same turn, so no
/// frame shows an empty tab (the owner's report of 2026-11-18, "the app seems to be full of these flickers").
@MainActor
package protocol TabContentWait: AnyObject {
    /// Whether it shows nothing yet: no frame has applied its first read, or the read is under way and the loading
    /// wait has not passed.
    var showsNothingYet: Bool { get }
    /// Called each time it may have stopped showing nothing (the pane sets it while it waits).
    var mayShowSomething: (() -> Void)? { get set }
}
