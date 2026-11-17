/// Isolation of inserted text for bidirectional rendering (RENDER-09).
///
/// FabricRichText owns the full `BidiIsolation` of the rendering pipeline but sits at the same layer, so
/// this is the small part the formatter needs: wrap the text in a first-strong isolate, after repairing
/// isolate controls inside it that would otherwise leak out of the wrapper.
enum BidiIsolation {
    /// First strong isolate: the text takes the direction of its first strong character.
    private static let firstStrongIsolate: Unicode.Scalar = "\u{2068}"
    /// Pop directional isolate: closes the innermost open isolate.
    private static let popIsolate: Unicode.Scalar = "\u{2069}"

    /// `text` between U+2068 and U+2069, its characters unchanged except for unbalanced isolate controls.
    ///
    /// A pop with no initiator before it would close the wrapper early and let the rest of the text reorder
    /// the template, and an initiator with no pop would swallow the template that follows it, so the
    /// unmatched pop is dropped and each unmatched initiator is closed before the wrapper ends. Every other
    /// scalar, including embedding and override controls, is kept: the wrapper's pop ends them.
    static func isolate(_ text: String) -> String {
        var depth = 0
        var wrapped = String.UnicodeScalarView([firstStrongIsolate])
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x2066...0x2068:
                depth += 1
                wrapped.append(scalar)
            case 0x2069 where depth > 0:
                depth -= 1
                wrapped.append(scalar)
            case 0x2069:
                continue
            default:
                wrapped.append(scalar)
            }
        }
        wrapped.append(contentsOf: repeatElement(popIsolate, count: depth + 1))
        return String(wrapped)
    }
}
