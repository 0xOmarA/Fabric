package import AppKit

/// The inline identification marks shared by the compact preview and the full profile name.
@MainActor
package enum ProfileIdentityName {
    /// A verification seal or a presence mark on the name's baseline.
    package struct Mark {
        /// The template artwork.
        let image: NSImage
        /// The box placed by AppKit relative to the text baseline.
        let bounds: CGRect
        /// The space before this mark, when it is separate from the image's box.
        let separated: Bool
        /// The mark's independent ink, if it takes a different role from the name.
        let ink: NSColor?

        /// Takes the resolved mark and its measured inline slot.
        package init(image: NSImage, bounds: CGRect, separated: Bool = false, ink: NSColor? = nil) {
            self.image = image
            self.bounds = bounds
            self.separated = separated
            self.ink = ink
        }
    }

    /// Composes the name, optional localized own-name suffix and the marks in reading order.
    package static func text(
        _ name: String, suffix: String? = nil, aside: (text: String, ink: NSColor)? = nil, font: NSFont, ink: NSColor, marks: [Mark]
    ) -> NSAttributedString {
        let text = suffix.map { name + " " + $0 } ?? name
        let line = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
        if let aside {
            line.append(NSAttributedString(string: " " + aside.text, attributes: [.font: font, .foregroundColor: aside.ink]))
        }
        for mark in marks {
            if mark.separated { line.append(NSAttributedString(string: " ")) }
            let attachment = NSTextAttachment()
            attachment.image = mark.image
            attachment.bounds = mark.bounds
            line.append(NSAttributedString(attachment: attachment))
            if let ink = mark.ink {
                line.addAttribute(.foregroundColor, value: ink, range: NSRange(location: line.length - 1, length: 1))
            }
        }
        return line
    }
}
