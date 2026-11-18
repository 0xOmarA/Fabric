package import FabricOrdering

/// Where a view model asks for a frame (ES 1.8.3).
///
/// FabricUI's `FrameScheduler` implements it over the window's display link, which runs only while some
/// client has asked for a frame, so an idle app has no running display link (PERF-05). FabricPresentation
/// imports no AppKit (backbone 1.1), so window facts and frames reach it only through this protocol. Tests drive
/// frames by hand with a scheduler of their own.
///
/// ```swift
/// scheduler.requestFrame(for: query)   // after a wakeup or a finished job
/// // at the next display-link callback the scheduler calls query.frame(tick) once
/// ```
package protocol FrameScheduling: AnyObject {
    /// Asks for one call of `client.frame(_:)` at the next frame. Asking again before that frame changes nothing:
    /// a client gets at most one call per frame.
    func requestFrame(for client: any FrameClient)
}

/// A consumer of frames: a live query that drains, reads and applies at most once per frame (ES 1.8.3).
package protocol FrameClient: AnyObject {
    /// Runs this client's work of one frame.
    func frame(_ tick: FrameTick)
}

/// One frame of the scheduler: its number, increasing by one per display-link callback that had work.
///
/// Presentation never reads a clock to decide anything (backbone 3.7); frames are counted, so "one application
/// per frame" is a property of numbers a test can check.
nonisolated package struct FrameTick: Sendable, Hashable, KeyedComparable {
    /// The frame's number.
    package let number: UInt64

    /// A frame of a scheduler's sequence.
    package init(number: UInt64) {
        self.number = number
    }

    /// Frames are ordered, and equal, by number (`KeyedComparable` owns the operators).
    package var orderKey: UInt64 {
        number
    }
}
