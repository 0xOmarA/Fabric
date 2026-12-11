internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings

struct MessageReceiptTarget: Equatable {
    let row: TimelineRowID
    let event: EventId?
    let delivery: String
}

extension TimelineViewController {
    private static let deliveredReceiptImage = receiptImage(read: false)
    private static let readReceiptImage = receiptImage(read: true)

    func makeMessageReceiptButton() -> NSButton {
        let button = NSButton(image: Self.deliveredReceiptImage, target: self, action: #selector(showMessageReceiptReaders(_:)))
        button.isBordered = false
        button.imageScaling = .scaleNone
        button.contentTintColor = FabricColor.color(.metaText)
        button.setAccessibilityIdentifier("fabric.timeline.message-receipt")
        return button
    }

    /// Reads one status per visible conversation or thread. Receipt changes update only its button.
    func updateMessageReceipt() {
        guard showsMessageReceipts, attention == .reported, let model, model.holdsNewestRows,
              let index = displayed.lastIndex(where: { item in
                  if case .outgoing = item.content { return true }
                  return MessageMenuReceipts.seenEvent(of: item) != nil
              }) else {
            clearMessageReceipt()
            return
        }
        let item = displayed[index]
        let event = MessageMenuReceipts.seenEvent(of: item)
        if case .thread(let root) = model.key.thread, event == root {
            clearMessageReceipt()
            return
        }
        guard let delivery = MessageMenuReceipts.delivery(of: item, times: model.formatter, today: rowContext.today),
              delivery.symbol == .checkmark else {
            clearMessageReceipt()
            return
        }
        messageReceiptRow = index
        let target = MessageReceiptTarget(row: item.id, event: event, delivery: delivery.title)
        if messageReceiptTarget != target {
            messageReceiptTask?.cancel()
            messageReceiptTask = nil
            messageReceiptTarget = target
            renderMessageReceipt(target)
            if let event {
                let changes = model.receiptChanges()
                messageReceiptTask = tasks.spawnCancellable { [weak self, weak model] in
                    await self?.readMessageReceipt(event, target: target, model: model)
                    for await _ in changes.wakeups where changes.moved() {
                        await self?.readMessageReceipt(event, target: target, model: model)
                    }
                }
            }
        }
        placeMessageReceipt()
    }

    private func readMessageReceipt(_ event: EventId, target: MessageReceiptTarget, model: TimelineModel?) async {
        guard let model, !Task.isCancelled else { return }
        let order = await model.readerOrder(of: event, excluding: nil)
        let prefix = Array((order ?? []).prefix(3))
        let named = prefix.isEmpty ? [] : (await model.named(prefix) ?? [])
        guard !Task.isCancelled, self.model === model, messageReceiptTarget == target else { return }
        let names = named.map { reader in
            let name = MessageMenuReceipts.displayName(of: reader).split(whereSeparator: \.isNewline).joined(separator: " ")
            let prefix = name.prefix(40)
            return prefix.endIndex == name.endIndex ? name : String(prefix) + "…"
        }
        renderMessageReceipt(target, count: order?.count, names: names, unavailable: order == nil)
    }

    private func renderMessageReceipt(_ target: MessageReceiptTarget, count: Int? = nil, names: [String] = [], unavailable: Bool = false) {
        let label: String
        let lines: [String]
        if let count, count > 0 {
            label = L10n.actionsMenuSeenBy(count: count)
            lines = [label] + names + (names.isEmpty || count <= names.count ? [] : [L10n.messageReceiptMoreReaders(count: count - names.count)])
        } else {
            label = target.delivery
            lines = [label] + (unavailable ? [L10n.actionsMenuSeenByUnavailable()] : count == 0 ? [L10n.messageReceiptNone()] : [])
        }
        let button = messageReceiptButton
        button.image = (count ?? 0) > 0 ? Self.readReceiptImage : Self.deliveredReceiptImage
        let help = lines.joined(separator: "\n")
        if button.toolTip != help { button.toolTip = help }
        button.setAccessibilityLabel(label)
        button.setAccessibilityHelp(help)
        button.isEnabled = target.event != nil
    }

    /// The mark occupies the existing trailing gutter and follows its row without affecting text or scroll geometry.
    func placeMessageReceipt() {
        guard let index = messageReceiptRow, index < table.numberOfRows else {
            if messageReceiptTarget != nil { messageReceiptButton.removeFromSuperview() }
            return
        }
        let row = view.convert(table.rect(ofRow: index), from: table)
        let viewport = view.convert(scrollView.contentView.bounds, from: scrollView.contentView)
        let frame = NSRect(x: row.maxX - TimelineRowMetrics.trailingInset, y: row.minY + 1, width: 12, height: 19)
        if viewport.contains(frame) {
            if !messageReceiptButton.isDescendant(of: view) { view.addSubview(messageReceiptButton) }
            if messageReceiptButton.frame != frame { messageReceiptButton.frame = frame }
        } else {
            messageReceiptButton.removeFromSuperview()
        }
    }

    func clearMessageReceipt() {
        guard messageReceiptTarget != nil else { return }
        messageReceiptTask?.cancel()
        messageReceiptTask = nil
        messageReceiptTarget = nil
        messageReceiptRow = nil
        messageReceiptButton.removeFromSuperview()
    }

    @objc private func showMessageReceiptReaders(_ sender: NSButton) {
        guard let event = messageReceiptTarget?.event else { return }
        showSeenBy(event, excluding: nil)
    }

    private static func receiptImage(read: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 11), flipped: false) { _ in
            NSColor.black.setStroke()
            let strokes = NSBezierPath()
            strokes.lineWidth = 1.15
            strokes.lineCapStyle = .round
            strokes.lineJoinStyle = .round
            let start: CGFloat = read ? 0.9 : 2.3
            strokes.move(to: NSPoint(x: start, y: 5.2))
            strokes.line(to: NSPoint(x: start + 2.4, y: 2.8))
            strokes.line(to: NSPoint(x: start + 7.1, y: 8))
            if read {
                strokes.move(to: NSPoint(x: 5.5, y: 2.8))
                strokes.line(to: NSPoint(x: 10.4, y: 8))
            }
            strokes.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}
