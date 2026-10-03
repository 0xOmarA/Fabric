package import FabricCore

/// Bidirectional isolation of user strings and per-paragraph base direction (ES 1.7.5, RENDER-09).
///
/// Every user string inserted into a localised template is wrapped in FSI…PDI, so a right-to-left name cannot
/// reorder the template around it; paragraphs take the direction of their first strong character. Copy
/// returns the source text, which never holds the added isolates.
///
/// ```swift
/// let line = template.replacing("%@", with: BidiIsolation.isolate(senderName))
/// ```
package enum BidiIsolation {
    /// First strong isolate: the text takes the direction of its first strong character.
    package static let firstStrongIsolate: Unicode.Scalar = "\u{2068}"
    /// Pop directional isolate: closes the innermost open isolate.
    package static let popIsolate: Unicode.Scalar = "\u{2069}"

    /// `text` between U+2068 and U+2069, its characters unchanged except for unbalanced isolate controls.
    ///
    /// A pop with no initiator before it would close the wrapper early and let the rest of the text reorder
    /// the template, and an initiator with no pop would swallow what follows the wrapper, so an unmatched pop
    /// is dropped and each unmatched initiator is closed before the wrapper ends. Embedding and override
    /// controls are kept: the wrapper's pop ends them.
    package static func isolate(_ text: String) -> String {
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

    /// User text isolated the same way.
    package static func isolate(_ text: UserText) -> UserText {
        UserText(isolate(text.revealForDisplay()))
    }

    /// The base direction of a paragraph: that of its first strong character outside isolates (UAX #9 rules
    /// P2 and P3), or `.neutral` when it has none and the surface's natural direction applies.
    ///
    /// Right-to-left is decided from the blocks of the right-to-left scripts (Hebrew, Arabic, Syriac, Thaana,
    /// N'Ko, Samaritan, Mandaic and their presentation forms and supplements); any other alphabetic character
    /// is left-to-right. That approximates the Bidi_Class property without depending on the OS's tables.
    package static func paragraphDirection(of text: String) -> ParagraphDirection {
        var isolateDepth = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x2066...0x2068:
                isolateDepth += 1
                continue
            case 0x2069:
                isolateDepth = max(0, isolateDepth - 1)
                continue
            default:
                break
            }
            guard isolateDepth == 0 else {
                continue
            }
            if rightToLeftRanges.contains(where: { $0.contains(scalar.value) }) || scalar.value == 0x200F {
                return .rightToLeft
            }
            if scalar.properties.isAlphabetic || scalar.value == 0x200E {
                return .leftToRight
            }
        }
        return .neutral
    }

    /// Code point ranges of the right-to-left scripts.
    private static let rightToLeftRanges: [ClosedRange<UInt32>] = [
        0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF,
    ]
}

/// The base direction of a paragraph.
package enum ParagraphDirection: Sendable, Hashable {
    /// The first strong character is left-to-right.
    case leftToRight
    /// The first strong character is right-to-left.
    case rightToLeft
    /// No strong character: the surface's natural direction applies.
    case neutral
}
