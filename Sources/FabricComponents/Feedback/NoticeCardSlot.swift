public import AppKit

/// The C37 notice slot under a conversation header, taking no space while there is no notice.
open class NoticeCardSlot: NSView {
    /// The clearance around a shown notice (DESIGN 3.20.3).
    private static let inset: CGFloat = 8
    /// The width of the host before its containing card lays it out.
    private static let initialWidth: CGFloat = 640

    /// The current C37 notice, if any.
    package private(set) var notice: NoticeCardView?
    /// The containing view observes changes to the fitted height.
    package var heightChanged: () -> Void = {}

    /// An empty slot under a conversation's header.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.initialWidth, height: 0))
        setAccessibilityElement(false)
    }

    /// Slots are created and supplied with notices by their host.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Top-down coordinates shared with the card.
    override public var isFlipped: Bool { true }

    /// Replaces the previous display and asks the host to place its content again.
    package func setNotice(_ notice: NoticeCardView?) {
        self.notice?.removeFromSuperview()
        self.notice = notice
        if let notice {
            addSubview(notice)
        }
        needsLayout = true
        heightChanged()
    }

    /// The notice fits inside the slot with the same clearance used when placed.
    package func height(forWidth width: CGFloat) -> CGFloat {
        guard let notice else {
            return 0
        }
        return 2 * Self.inset + notice.fittedHeight(forWidth: max(width - 2 * Self.inset, 0))
    }

    /// The containing view proposes the width and reads the resulting height.
    override public var fittingSize: CGSize {
        CGSize(width: bounds.width, height: height(forWidth: bounds.width))
    }

    /// Places the card against its measured inset.
    override public func layout() {
        super.layout()
        guard let notice else {
            return
        }
        let width = max(bounds.width - 2 * Self.inset, 0)
        let height = notice.fittedHeight(forWidth: width)
        notice.frame = CGRect(x: Self.inset, y: Self.inset, width: width, height: height)
        if abs(bounds.height - (height + 2 * Self.inset)) > 0.5 {
            heightChanged()
        }
    }
}

/// Connects the notice slot's measured height to its enclosing AppKit view.
package final class NoticeCardSlotController: NSViewController {
    /// The already-created slot that receives the current notice.
    private let host: NoticeCardSlot

    /// Mounts a conversation status slot.
    package init(host: NoticeCardSlot) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    /// The containing controller supplies its own notice slot.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The slot's changes invalidate the parent layout while it is mounted.
    override package func loadView() {
        view = host
        host.heightChanged = { [weak self] in
            self?.parent?.view.needsLayout = true
        }
    }
}
