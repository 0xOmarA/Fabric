package import FabricJSON
package import FabricProtocol

/// The effect of a matched rule, read from its `actions` (spec `push.md` "Actions", PN 1.6.1).
///
/// The historical `dont_notify` and `coalesce` are stripped, so `["dont_notify"]` is the same as `[]`
/// (spec "Historical Actions"); actions this build does not know are ignored. When a tweak is set twice the
/// last one wins, as servers apply them in order.
package struct PushActions: Sendable, Equatable {
    /// Whether the rule notifies.
    package let notify: NotifyAction
    /// The `sound` tweak.
    package let sound: SoundTweak
    /// The `highlight` tweak.
    package let highlight: HighlightTweak
    /// Other tweaks by name with their `value` verbatim; a tweak set without `value` is stored as `null`.
    package let otherTweaks: JSONObject

    /// Actions with the given parts.
    package init(notify: NotifyAction, sound: SoundTweak, highlight: HighlightTweak, otherTweaks: JSONObject = JSONObject()) {
        self.notify = notify
        self.sound = sound
        self.highlight = highlight
        self.otherTweaks = otherTweaks
    }

    /// The effect of a rule's wire `actions`.
    package init(_ actions: [PushAction]) {
        let folded = actions.reduce(into: ActionFold()) { fold, action in
            fold.apply(action)
        }
        self.init(notify: folded.notify, sound: folded.sound, highlight: folded.highlight, otherTweaks: folded.otherTweaks)
    }
}

/// `notify` present or not.
package enum NotifyAction: Sendable, Equatable {
    /// The actions contain `notify`.
    case notify
    /// No `notify` action.
    case silent
}

/// The `sound` tweak.
package enum SoundTweak: Sendable, Equatable {
    /// Absent.
    case none
    /// `default`.
    case standard
    /// `ring`.
    case ring
    /// Any other name, kept for the log; presented as `standard`.
    case named(String)

    /// The tweak a sound name denotes.
    init(name: String) {
        switch Array(name.utf8) {
        case Array("default".utf8): self = .standard
        case Array("ring".utf8): self = .ring
        default: self = .named(name)
        }
    }
}

/// The `highlight` tweak: absent means plain, present without a value means highlight (spec "Actions").
package enum HighlightTweak: Sendable, Equatable {
    /// Highlight.
    case highlight
    /// No highlight.
    case plain
}

/// The running result of reading actions in order.
private struct ActionFold {
    /// Whether `notify` was seen.
    var notify = NotifyAction.silent
    /// The last sound tweak.
    var sound = SoundTweak.none
    /// The last highlight tweak.
    var highlight = HighlightTweak.plain
    /// Other tweaks, the last value per name.
    var otherTweaks = JSONObject()

    /// Applies one action.
    mutating func apply(_ action: PushAction) {
        switch action {
        case .notify:
            notify = .notify
        case .dontNotify, .coalesce, .unknown:
            break
        case .setTweak(.sound(let name)):
            sound = SoundTweak(name: name)
        case .setTweak(.highlight(.omitted)), .setTweak(.highlight(.given(.on))):
            highlight = .highlight
        case .setTweak(.highlight(.given(.off))):
            highlight = .plain
        case .setTweak(.other(let name, .omitted)):
            otherTweaks[JSONKey(name)] = .null
        case .setTweak(.other(let name, .given(let value))):
            otherTweaks[JSONKey(name)] = value
        }
    }
}
