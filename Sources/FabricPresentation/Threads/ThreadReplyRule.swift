package import FabricCore

/// Whether an event may root a thread (`threading.md` 14 to 18): "It is not possible to create a thread from an event
/// which itself is the child of an event relationship (i.e., one with an `m.relates_to` property with a `rel_type`
/// property)". A rich reply, which carries only `m.in_reply_to`, may root one.
nonisolated package enum ThreadRooting: Sendable, Hashable {
    /// The event's content has no `m.relates_to.rel_type`: a thread may start from it.
    case mayRoot
    /// The event relates to another (`m.replace`, `m.annotation`, `m.reference`, `m.thread` or a type Fabric does not
    /// know), or its relation was not read: no thread may start from it.
    case related
}

/// What Reply in Thread does on a row (`threading.md` 14 to 21; R077): every message of a thread references its root, and
/// threads never nest.
///
/// - In the main timeline it starts the thread of the row's event, when that event may root one, and is withheld
///   otherwise (a thread reply, an edit, a reaction-like relation or an unknown one).
/// - In a thread's view it always answers within that thread, whatever the row: the root stays the thread's root, so a
///   thread reply never roots a nested thread. On the root itself that is the plain thread message.
///
/// The row's action list and the pane's handler both read this rule, and the composer refuses to start a thread from an
/// event it rejects, so no surface can build an event the spec rules out.
///
/// ```swift
/// switch ThreadReplyRule.target(of: event, rooting: header.rooting, in: timeline.thread) {
/// case .withheld: break
/// case .newThread(let root): composer.beginThread(root: root)
/// case .withinThread(let root, let event): composer.beginReply(to: event, thread: .thread(root: root))
/// }
/// ```
nonisolated package enum ThreadReplyRule {
    /// What Reply in Thread on `event`, whose relation makes it `rooting`, does in the timeline `timeline`.
    package static func target(of event: EventId, rooting: ThreadRooting, in timeline: ThreadSelection) -> ThreadReplyTarget {
        switch (timeline, rooting) {
        case (.thread(let root), _): .withinThread(root: root, replyingTo: event)
        case (.main, .mayRoot): .newThread(root: event)
        case (.main, .related): .withheld
        }
    }
}

/// What Reply in Thread does on one row.
nonisolated package enum ThreadReplyTarget: Sendable, Hashable {
    /// Nothing: the event may not root a thread, and the row is in the main timeline.
    case withheld
    /// Start the thread of this root: the composer writes the thread's plain messages.
    case newThread(root: EventId)
    /// Answer `replyingTo` inside the thread of `root`.
    case withinThread(root: EventId, replyingTo: EventId)
}
