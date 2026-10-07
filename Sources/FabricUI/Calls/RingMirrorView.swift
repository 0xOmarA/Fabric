package import AppKit
internal import FabricCore
internal import FabricVoIP
internal import FabricStrings

/// The row that mirrors a ringing call inside the app: who is calling and the Decline and Answer buttons.
///
/// The system notification is the only thing that rings (PN 1.9); this row is silent by construction, it owns no
/// sound and starts none, and it exists so a user looking at the app can answer without reaching for a banner.
/// The same row serves the ring mirror panel and the call waiting entry of an open call window.
package final class RingMirrorView: NSView {
    /// The text that says who is calling.
    private let caption: NSTextField
    /// The buttons, decline then answer.
    private var buttons: [CallControl: CallControlButton] = [:]

    /// A row for `content` naming the caller `name`; presses go to `onPress`.
    init(content: RingMirrorContent, name: UserText, onPress: @escaping (CallControl) -> Void) {
        caption = NSTextField(labelWithString: Self.text(content, name: name))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        caption.translatesAutoresizingMaskIntoConstraints = false
        caption.lineBreakMode = .byTruncatingTail
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.spacing = 12
        bar.translatesAutoresizingMaskIntoConstraints = false
        for state in content.controls {
            let button = CallControlButton(state: state, onPress: onPress)
            buttons[state.control] = button
            bar.addArrangedSubview(button)
        }
        let row = NSStackView(views: [caption, bar])
        row.orientation = .horizontal
        row.spacing = 16
        row.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityRole(.group)
        setAccessibilityLabel(caption.stringValue)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The button of `control`, when the row has it.
    package func button(for control: CallControl) -> CallControlButton? {
        buttons[control]
    }

    /// The caption of the row.
    package var text: String {
        caption.stringValue
    }

    /// The caption: "<name> is calling", with video or as a call waiting, from the generated strings.
    private static func text(_ content: RingMirrorContent, name: UserText) -> String {
        switch (content.setting, content.facts.media) {
        case (.whileInCall, _): L10n.callWaiting(caller: name)
        case (.alone, .voice): L10n.incomingVoiceCall(caller: name)
        case (.alone, .video): L10n.incomingVideoCall(caller: name)
        }
    }
}
