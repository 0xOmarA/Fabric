package import AppKit

/// Keeps the list and conversation flush at their shared divider during a Home or DM width change.
package final class ListWidthTransition {
    /// The current transition's layers, cleared when the next destination is chosen.
    private var layers: [CALayer] = []

    /// One list transition for a shell.
    package init() {}

    /// Installs the destination list and reading layout before animating their two visible edges.
    package func perform(
        reduced: Bool, duration: TimeInterval, host: NSView, list: NSView, conversation: NSView, conversationFill: NSView, apply: () -> Void
    ) {
        for layer in layers {
            layer.removeAnimation(forKey: "listWidth.bounds")
            layer.removeAnimation(forKey: "listWidth.position")
        }
        layers.removeAll()
        if reduced {
            apply()
            return
        }
        let oldList = list.convert(list.bounds, to: host)
        let oldConversation = conversation.convert(conversation.bounds, to: host)
        apply()
        let newList = list.convert(list.bounds, to: host)
        let newConversation = conversation.convert(conversation.bounds, to: host)
        resize(list.layer, widthDelta: oldList.width - newList.width, leftDelta: oldList.minX - newList.minX, duration: duration)
        let widthDelta = oldConversation.width - newConversation.width
        resize(conversation.layer, widthDelta: widthDelta, leftDelta: oldConversation.minX - newConversation.minX, duration: duration)
        resize(conversationFill.layer, widthDelta: widthDelta, leftDelta: 0, duration: duration)
    }

    /// Animates the destination's paint from the earlier width and leading position.
    private func resize(_ layer: CALayer?, widthDelta: CGFloat, leftDelta: CGFloat, duration: TimeInterval) {
        guard let layer, layer.bounds.width + widthDelta > 0, widthDelta != 0 || leftDelta != 0 else { return }
        var bounds = layer.bounds
        bounds.size.width += widthDelta
        let shift = leftDelta + widthDelta * layer.anchorPoint.x
        animate(layer, property: "bounds", from: bounds, duration: duration)
        animate(layer, property: "position", from: CGPoint(x: layer.position.x + shift, y: layer.position.y), duration: duration)
        layers.append(layer)
    }

    /// Presents an ease-out change over the committed model layer.
    private func animate(_ layer: CALayer, property: String, from: Any, duration: TimeInterval) {
        let animation = CABasicAnimation(keyPath: property)
        animation.fromValue = from
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: "listWidth.\(property)")
    }
}
