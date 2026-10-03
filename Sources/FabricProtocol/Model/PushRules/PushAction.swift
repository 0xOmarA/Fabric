package import FabricJSON

/// One element of a push rule's `actions` (spec `push.md` "Actions"). Open: an action this model does not
/// recognise, or a tweak object with keys beyond `set_tweak` and `value`, is kept verbatim as `unknown`, so
/// actions always re-encode unchanged. FabricPush derives its `PushActions`
/// (notify, sound, highlight) from these and strips the historical `dont_notify` and `coalesce` (PN 1.6.1).
package enum PushAction: Sendable, Equatable {
    /// `"notify"`.
    case notify
    /// `"dont_notify"`, historical; means nothing in v1.19.
    case dontNotify
    /// `"coalesce"`, historical; means nothing in v1.19.
    case coalesce
    /// `{"set_tweak": ..., "value": ...}`.
    case setTweak(PushTweak)
    /// Any other action, verbatim.
    case unknown(JSONValue)

    /// Reads one action; unknown shapes are kept verbatim, so only a value nested too deep to materialise
    /// fails.
    package init(json: JSONView) throws(JSONDecodingError) {
        let value = try json.value()
        self = Self.recognise(value) ?? .unknown(value)
    }

    /// The action's JSON value.
    package func jsonValue() -> JSONValue {
        switch self {
        case .notify: "notify"
        case .dontNotify: "dont_notify"
        case .coalesce: "coalesce"
        case .setTweak(let tweak): tweak.jsonValue()
        case .unknown(let value): value
        }
    }

    /// The known action `value` denotes, if any.
    private static func recognise(_ value: JSONValue) -> PushAction? {
        switch value {
        case .string(let name):
            switch Array(name.utf8) {
            case Array("notify".utf8): return .notify
            case Array("dont_notify".utf8): return .dontNotify
            case Array("coalesce".utf8): return .coalesce
            default: return nil
            }
        case .object(let object):
            return PushTweak(object).map(PushAction.setTweak)
        case .null, .bool, .number, .array:
            return nil
        }
    }
}

/// A tweak set by an action.
package enum PushTweak: Sendable, Equatable {
    /// `sound` with its sound name (`default`, `ring`, or another name).
    case sound(String)
    /// `highlight`, with `value` omitted (meaning `true`) or given.
    case highlight(TweakFlag)
    /// Any other tweak name with its value, if any.
    case other(name: String, value: TweakValue)

    /// The tweak an action object denotes; `nil` for objects with other keys or ill-typed known tweaks.
    init?(_ object: JSONObject) {
        guard object.keys.allSatisfy({ $0 == "set_tweak" || $0 == "value" }), object.keys.count == Set(object.keys).count,
            case .string(let name) = object["set_tweak"]
        else {
            return nil
        }
        let value = object["value"]
        switch (Array(name.utf8), value) {
        case (Array("sound".utf8), .string(let sound)?):
            self = .sound(sound)
        case (Array("sound".utf8), _):
            return nil
        case (Array("highlight".utf8), .none):
            self = .highlight(.omitted)
        case (Array("highlight".utf8), .bool(let flag)?):
            self = .highlight(.given(flag ? .on : .off))
        case (Array("highlight".utf8), .some):
            return nil
        default:
            self = .other(name: name, value: value.map(TweakValue.given) ?? .omitted)
        }
    }

    /// The action object.
    func jsonValue() -> JSONValue {
        switch self {
        case .sound(let sound):
            ["set_tweak": "sound", "value": .string(sound)]
        case .highlight(.omitted):
            ["set_tweak": "highlight"]
        case .highlight(.given(let state)):
            ["set_tweak": "highlight", "value": .bool(state == .on)]
        case .other(let name, .omitted):
            ["set_tweak": .string(name)]
        case .other(let name, .given(let value)):
            ["set_tweak": .string(name), "value": value]
        }
    }
}

/// The `value` of the `highlight` tweak.
package enum TweakFlag: Sendable, Equatable {
    /// `value` omitted: highlight (spec default `true`).
    case omitted
    /// `value` given.
    case given(TweakState)
}

/// A boolean tweak value.
package enum TweakState: Sendable, Equatable {
    /// `true`.
    case on
    /// `false`.
    case off
}

/// The `value` of a tweak this model does not interpret.
package enum TweakValue: Sendable, Equatable {
    /// No `value`.
    case omitted
    /// The `value`, verbatim.
    case given(JSONValue)
}
