package import AppKit

/// The text and linked segments of a C64 coverage note or list of suggested corrections.
@MainActor
package struct SearchResultLinkContent {
    /// Plain text and one optional target, in reading order.
    package struct Segment {
        /// The segment's words or whitespace.
        package let text: String
        /// The existing action it represents, if any.
        package let link: String?

        /// A fragment with optional activation.
        package init(_ text: String, link: String? = nil) {
            self.text = text
            self.link = link
        }
    }

    /// The formatted line passed to the common link view.
    package let text: NSAttributedString
    /// The exact UTF-16 range of each native link.
    package let links: [SearchTextLink]

    /// Formats the fragment list once for drawing, hit testing and accessibility.
    package init(_ segments: [Segment], plain: [NSAttributedString.Key: Any], linked: [NSAttributedString.Key: Any]) {
        let line = NSMutableAttributedString()
        var targets: [SearchTextLink] = []
        for segment in segments {
            var attributes = plain
            if let link = segment.link {
                attributes.merge(linked) { _, override in override }
                attributes[.link] = link
                targets.append(SearchTextLink(
                    range: NSRange(location: line.length, length: (segment.text as NSString).length), link: link))
            }
            line.append(NSAttributedString(string: segment.text, attributes: attributes))
        }
        text = line
        links = targets
    }
}
