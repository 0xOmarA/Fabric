package import AppKit

/// A history boundary scrolls with the last notification. Short lists keep the explanation beside its action.
final class ActivityHistoryFooter: NSTableCellView {
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton(title: "", target: nil, action: nil)
    private var load: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let stack = NSStackView(views: [notice, button])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            notice.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        button.target = self
        button.action = #selector(loadHistory)
    }

    required init?(coder: NSCoder) { nil }

    func show(message: String?, action: String?, style: ActivityFeedStyle, load: @escaping () -> Void) {
        self.load = load
        notice.font = style.font(13)
        notice.textColor = style.metadata
        notice.stringValue = message ?? ""
        notice.isHidden = message == nil
        button.title = action ?? ""
        button.isHidden = action == nil
    }

    static func height(message: String?, hasAction: Bool, width: CGFloat, style: ActivityFeedStyle) -> CGFloat {
        let rect = ((message ?? "") as NSString).boundingRect(
            with: CGSize(width: max(1, width - 32), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: style.font(13)])
        return 18 + ceil(rect.height) + (hasAction ? 30 : 0)
    }

    @objc private func loadHistory() { load?() }
}
