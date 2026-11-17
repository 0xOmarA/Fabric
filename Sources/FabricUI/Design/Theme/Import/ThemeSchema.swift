/// The JSON Schema of the theme file (DESIGN.md 2.7.6), as Fabric publishes it in the repository
/// (`docs/design/themes/fabric-theme-1.schema.json`, which must equal this text: `publishedSchemaIsTheFormatsOwn`) and in
/// Help: every role a theme may set, a colour's form, and the file's keys. An editor that reads it completes the role
/// names and marks a role or key the format does not have; Fabric checks the same rules itself (`ThemeFile`) and never
/// fetches the schema.
nonisolated package enum ThemeSchema {
    /// The schema's text.
    package static func document() -> String {
        let roles = ThemeRoleCatalog.settable.map(\.name)
        var lines = [
            "{",
            "  \"$schema\": \"https://json-schema.org/draft/2020-12/schema\",",
            "  \"$id\": \"\(ImportedTheme.schemaIdentifier)\",",
            "  \"title\": \"Fabric theme\",",
            "  \"description\": \"A Fabric theme: a name, an optional author, and a light palette, a dark palette or both. Each palette maps role names to colours written #RRGGBB or #RRGGBBAA; a role left out keeps Fabric's own colour, and so does every appearance the theme gives no palette for and everything under Increase Contrast. Fabric's own colours (the reds, presence, focus rings, the marks of encryption and verification, warnings, generated pictures, calls and the colours macOS gives) cannot be set.\",",
            "  \"type\": \"object\",",
            "  \"additionalProperties\": false,",
            "  \"required\": [\"$schema\", \"version\", \"name\"],",
            "  \"anyOf\": [{\"required\": [\"light\"]}, {\"required\": [\"dark\"]}],",
            "  \"properties\": {",
            "    \"$schema\": {\"const\": \"\(ImportedTheme.schemaIdentifier)\"},",
            "    \"version\": {\"const\": \(ImportedTheme.version)},",
            "    \"name\": {\"type\": \"string\", \"minLength\": 1, \"maxLength\": \(ThemeFile.maximumNameLength)},",
            "    \"author\": {\"type\": \"string\", \"minLength\": 1, \"maxLength\": \(ThemeFile.maximumNameLength)},",
            "    \"light\": {\"$ref\": \"#/$defs/palette\"},",
            "    \"dark\": {\"$ref\": \"#/$defs/palette\"},",
            "    \"adjusted\": {",
            "      \"description\": \"The colours Fabric moved to their nearest passing contrast when the theme was brought in, with the colour each came from.\",",
            "      \"type\": \"array\",",
            "      \"items\": {",
            "        \"type\": \"object\",",
            "        \"additionalProperties\": false,",
            "        \"required\": [\"palette\", \"role\", \"from\"],",
            "        \"properties\": {",
            "          \"palette\": {\"enum\": [\"light\", \"dark\"]},",
            "          \"role\": {\"type\": \"string\"},",
            "          \"from\": {\"$ref\": \"#/$defs/colour\"}",
            "        }",
            "      }",
            "    }",
            "  },",
            "  \"$defs\": {",
            "    \"colour\": {\"type\": \"string\", \"pattern\": \"^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$\"},",
            "    \"palette\": {",
            "      \"type\": \"object\",",
            "      \"additionalProperties\": false,",
            "      \"minProperties\": 1,",
            "      \"properties\": {",
        ]
        for (index, role) in roles.enumerated() {
            lines.append("        \"\(role)\": {\"$ref\": \"#/$defs/colour\"}" + (index < roles.count - 1 ? "," : ""))
        }
        lines += ["      }", "    }", "  }", "}"]
        return lines.joined(separator: "\n") + "\n"
    }
}
