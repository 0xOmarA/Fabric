internal import Foundation

/// A theme the person brought in, as the running app draws it (DESIGN.md 2.7.6): Aubergine's record with the file's
/// colours in light and in dark; Increase Contrast keeps Fabric's own values in both, as does every role the file leaves
/// out. The roles the file sets that this Fabric does not draw from a theme are named, so the pane can say which colours
/// were not applied: `link` and `mentionOtherText`, which the transcript bakes into its lines once per text size and
/// appearance (`TextInks.roles`), so a theme switch or Increase Contrast would not reach them.
nonisolated package struct AppliedTheme: Sendable, Equatable {
    /// The record views draw with.
    package let theme: FabricTheme
    /// The role names the file sets that this Fabric does not apply, sorted, each once.
    package let notApplied: [String]
}

nonisolated extension ImportedTheme {
    /// The theme as the running app draws it: each theme role the file sets takes its colour in the palette's appearance;
    /// `field` and `fieldEnd` replace the field's gradient there (flat in `field` without `fieldEnd`) and drop its glows;
    /// `listPane` makes the list pane one opaque fill; each content role takes its colour in the palette's appearance
    /// (`FabricTheme.content`).
    package var applied: AppliedTheme {
        var notApplied: Set<String> = []
        var record = Self.record(of: .aubergine)
        record["name"] = name
        for appearance in ThemeAppearance.allCases {
            guard let palette = palettes[appearance] else {
                continue
            }
            let key = appearance.rawValue
            for (role, colour) in palette.colours {
                switch ThemeRoleCatalog.status(of: role) {
                case .settable(.theme(let themed)):
                    Self.set(&record, ["colours", themed.rawValue, key], to: ThemeColour(value: colour).text)
                case .settable(.surface(.listPane)):
                    Self.set(&record, ["listWash", key], to: ["opaque": ThemeColour(value: colour).text])
                case .settable(.surface(.field)), .settable(.surface(.fieldEnd)):
                    break
                case .settable(.content(let content)) where Self.bakedIntoTheTranscript.contains(content):
                    notApplied.insert(role)
                case .settable(.content(let content)):
                    var values = (record["content"] as? [String: Any])?[content.rawValue] as? [String: Any]
                        ?? ["light": NSNull(), "dark": NSNull(), "lightIC": NSNull(), "darkIC": NSNull()]
                    values[key] = ThemeColour(value: colour).text
                    Self.set(&record, ["content", content.rawValue], to: values)
                case .fabricsOwn, .unknown:
                    notApplied.insert(role)
                }
            }
            let field = palette.colours[ThemeSurface.field.rawValue], end = palette.colours[ThemeSurface.fieldEnd.rawValue]
            if field != nil || end != nil {
                let aubergine = FabricTheme.aubergine.field.base.value(in: appearance.appearance)
                let top = field ?? aubergine.stops.first?.colour.value ?? FabricColor.clear
                let stops: [[String: Any]] = [
                    ["colour": ThemeColour(value: top).text, "location": 0], ["colour": ThemeColour(value: end ?? top).text, "location": 1],
                ]
                Self.set(&record, ["field", "base", key], to: ["angle": aubergine.angle, "stops": stops])
                Self.set(&record, ["field", "lifts", key], to: [Any]())
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: record), let theme = try? JSONDecoder().decode(FabricTheme.self, from: data) else {
            // Aubergine's own record always decodes with colours written as it writes them; a failure leaves Aubergine.
            return AppliedTheme(theme: .aubergine, notApplied: palettes.values.flatMap(\.colours.keys).sorted())
        }
        return AppliedTheme(theme: theme, notApplied: notApplied.sorted())
    }

    /// The content roles the transcript bakes into its lines (`TextInks.roles`), which a theme does not set.
    static let bakedIntoTheTranscript: Set<ColourRole> = [.link, .mentionOtherText]

    /// `theme`'s record as JSON objects.
    private static func record(of theme: FabricTheme) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(theme), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return object
    }

    /// Sets the value at `path` in `object`, making the objects on the way.
    private static func set(_ object: inout [String: Any], _ path: [String], to value: Any) {
        guard let first = path.first else {
            return
        }
        if path.count == 1 {
            object[first] = value
            return
        }
        var inner = object[first] as? [String: Any] ?? [:]
        set(&inner, Array(path.dropFirst()), to: value)
        object[first] = inner
    }
}
