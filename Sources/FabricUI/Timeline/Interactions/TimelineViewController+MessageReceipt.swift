package import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricTextLayout

struct MessageReceiptTarget: Equatable {
    let row: TimelineRowID
    let event: EventId?
    let delivery: String
}

/// The receipt shares the row's text and card geometry and takes no room from the message.
nonisolated enum MessageReceiptLayout {
    static let side: CGFloat = 16

    /// Keep the target clear of the scrollbar. Below the avatar and hover time
    /// the gutter is free, so a wide picture can keep the mark beside its corner.
    static func frame(beside line: CGRect, contentWidth: CGFloat) -> CGRect {
        let gap: CGFloat = 5
        let y = max(line.minY, line.maxY - side)
        let after = ceil(line.maxX) + gap
        let before = floor(min(line.minX, TimelineRowMetrics.textLeading)) - gap - side
        let clearsAvatar = y >= TimelineRowMetrics.avatarTop + TimelineRowMetrics.avatarSide + gap
        let x = after + side <= contentWidth - 14 ? after : (clearsAvatar ? max(3, before) : 3)
        return CGRect(x: x, y: y, width: side, height: side)
    }
}

extension RowDrawing {
    /// A clock and, where they fit, the actual status words. Reuse the
    /// receipt's placement so a late send never changes line breaks or height.
    mutating func showPending(_ words: String?, beside line: CGRect, width: CGFloat, scale: TranscriptScale) {
        let frame = MessageReceiptLayout.frame(beside: line, contentWidth: width)
        let clock = CGRect(x: frame.minX + 1, y: max(0, (line.midY - 6).rounded()), width: 12, height: 12)
        marks.append(RowMark(frame: clock, shape: .symbol(.clock, size: 12, weight: .regular, colour: .metaText)))
        guard let words, frame.minX > line.maxX else { return }
        let font = FabricFont.font(.receiptLine, scale: scale)
        let size = ceil(TimelineRowLines.measure(words, font: font)) + 2
        let x = clock.maxX + 4
        let height = ceil(font.ascender - font.descender) + 1
        guard x + size <= width - 14 else { return }
        let rect = CGRect(x: x, y: (line.midY - height / 2).rounded(), width: size, height: height)
        lines.append(RowLine(text: words, frame: rect, style: .status, font: font))
    }
}

/// Presents the same receipt and reader preview on a transcript or the latest reply of a thread card.
package final class MessageReceiptIndicator: NSObject {
    private let tasks = ModelTasks()
    private let openReaders: () -> Void

    package init(openReaders: @escaping () -> Void) {
        self.openReaders = openReaders
        super.init()
    }

    package private(set) lazy var button: IconButton = {
        let button = IconButton(image: MessageReceiptGlyph.delivered, tint: .metaText, label: "",
                                shape: IconButtonShape(side: MessageReceiptLayout.side, radius: 4))
        button.target = self
        button.action = #selector(press)
        button.accessibilityPress = { [weak self, weak button] in
            guard let self, button?.isEnabled == true else { return false }
            TimelineMessageElement.afterAnswering { [weak self] in self?.press() }
            return true
        }
        button.disabledAlpha = 1
        button.setAccessibilityIdentifier("fabric.timeline.message-receipt")
        button.cell?.setAccessibilityIdentifier("fabric.timeline.message-receipt")
        return button
    }()

    package func show(delivery: String, source: SeenBySheetController.Source?) {
        stop()
        render(delivery: delivery)
        button.isEnabled = source != nil
        guard let source else { return }
        let changes = source.changes?()
        tasks.spawn { [weak self] in
            await self?.refresh(delivery: delivery, source: source)
            if let changes {
                for await _ in changes.wakeups where changes.moved() {
                    await self?.refresh(delivery: delivery, source: source)
                }
            }
        }
    }

    package func stop() {
        tasks.cancelAll()
        if Tooltips.shared.target === button { Tooltips.shared.dismiss() }
    }

    @objc private func press() { openReaders() }

    private func refresh(delivery: String, source: SeenBySheetController.Source) async {
        guard !Task.isCancelled else { return }
        let order = await source.order()
        guard !Task.isCancelled else { return }
        let prefix = Array((order ?? []).prefix(3))
        let named = prefix.isEmpty ? [] : (await source.names(prefix) ?? [])
        guard !Task.isCancelled else { return }
        let names = named.map { reader in
            let name = MessageMenuReceipts.displayName(of: reader).split(whereSeparator: \.isNewline).joined(separator: " ")
            if let handle = reader.identity?.compact {
                return name.count + handle.count + 3 <= 40 ? name + " · " + handle : handle
            }
            return name.count > 40 ? String(name.prefix(40)) + "…" : name
        }
        render(delivery: delivery, count: order?.count, names: names, unavailable: order == nil)
    }

    private func render(delivery: String, count: Int? = nil, names: [String] = [], unavailable: Bool = false) {
        let label: String
        let details: [String]
        if let count, count > 0 {
            label = L10n.actionsMenuSeenBy(count: count)
            details = names + (names.isEmpty || count <= names.count ? [] : [L10n.messageReceiptMoreReaders(count: count - names.count)])
        } else {
            label = delivery
            details = unavailable ? [L10n.actionsMenuSeenByUnavailable()] : count == 0 ? [L10n.messageReceiptNone()] : []
        }
        let image = (count ?? 0) > 0 ? MessageReceiptGlyph.read : MessageReceiptGlyph.delivered
        if button.image !== image { button.image = image }
        let tooltip = SlackTooltip(label, subtitle: details.isEmpty ? nil : details.joined(separator: "\n"), placement: .above)
        if button.slackTooltip != tooltip {
            button.slackTooltip = tooltip
            HoverCard.shared.updateContent(tooltip.content, for: button)
        }
        button.setVoiceOverLabel(label)
        button.setVoiceOverHelp(([label] + details).joined(separator: "\n"))
    }
}

extension TimelineViewController {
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
            messageReceiptTarget = target
            let source = event.map { event in
                let changes = model.receiptChanges()
                return SeenBySheetController.Source(
                    order: { [weak model] in await model?.readerOrder(of: event, excluding: nil) },
                    names: { [weak model] in await model?.named($0) },
                    changes: { changes })
            }
            messageReceipt.show(delivery: delivery.title, source: source)
        }
        placeMessageReceipt()
    }

    /// Gives the reusable mark to the matching live row, which follows its body through layout, scrolling and reuse.
    func placeMessageReceipt() {
        guard let target = messageReceiptTarget, let index = messageReceiptRow, index < table.numberOfRows,
              let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView, row.item?.id == target.row else {
            messageReceiptHost?.mountMessageReceipt(nil)
            messageReceiptHost = nil
            return
        }
        if messageReceiptHost !== row {
            messageReceiptHost?.mountMessageReceipt(nil)
            messageReceiptHost = row
        }
        row.mountMessageReceipt(messageReceipt.button)
    }

    func clearMessageReceipt() {
        guard messageReceiptTarget != nil else { return }
        messageReceipt.stop()
        messageReceiptTarget = nil
        messageReceiptRow = nil
        messageReceiptHost?.mountMessageReceipt(nil)
        messageReceiptHost = nil
    }

    func openMessageReceiptReaders() {
        guard let event = messageReceiptTarget?.event else { return }
        showSeenBy(event, excluding: nil)
    }
}
