package import AppKit
internal import FabricComponents
package import FabricVoIP

/// Connects the call's permitted tones to the keypad's visible and typed actions.
@MainActor
package final class CallKeypadController: NSViewController {
    /// The window hands off each tone to the active call.
    private let send: (DialTone) -> Void
    /// Returns to the call's More button.
    private let cancel: () -> Void

    /// Constructs the keypad for the current call.
    package init(cancel: @escaping () -> Void = {}, send: @escaping (DialTone) -> Void) {
        self.cancel = cancel
        self.send = send
        super.init(nibName: nil, bundle: nil)
    }

    /// The controller requires the current call's action.
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The key for a tone in the currently visible keypad.
    package func key(for tone: DialTone) -> NSButton? {
        loadViewIfNeeded()
        return (view as? CallKeypadView)?.key(tone.character)
    }

    /// Supplies the call's available actions and native pointer policy.
    override package func loadView() {
        let keys = DialTone.keypad.map { tone in
            CallKeypadKey(tone.character, spoken: Self.name(of: tone)) { [weak self] in self?.send(tone) }
        }
        view = CallKeypadView(
            keys: keys, title: CallStrings.keypad, font: CallType.keypadKey,
            background: { FabricColor.resolved(.menuCardFill, in: DesignAppearance($0)).color }, cancel: cancel
        ) {
            CallPressableButton(frame: .zero)
        }
    }

    /// The visible keypad owns typed digits and Tab remains on its buttons.
    override package func viewDidAppear() {
        super.viewDidAppear()
        KeyViewLoop.link(DialTone.keypad.compactMap { key(for: $0) }, replacing: [])
        FormKit.window(of: view)?.makeFirstResponder(view)
    }

    /// Gives the non-digit keys their spoken names.
    static func name(of tone: DialTone) -> String? {
        switch tone {
        case .star: CallStrings.keypadStar
        case .pound: CallStrings.keypadPound
        case .one, .two, .three, .four, .five, .six, .seven, .eight, .nine, .zero: nil
        }
    }
}
