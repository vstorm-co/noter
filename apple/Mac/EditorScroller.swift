import AppKit

/// The scroll bar of the editor since macOS 26. With its own scroller, a scroll view under the title bar fades its text
/// out there, and the glass buttons would have nothing to show. AppKit has no other switch for that.
final class EditorScroller: NSScroller {
    private static let thickness: CGFloat = 16
    /// Below the floating buttons.
    private static let top: CGFloat = 52
    private weak var scroll: NSScrollView?

    static func install(in scroll: NSScrollView) {
        scroll.hasVerticalScroller = false
        let bar = EditorScroller(frame: NSRect(x: 0, y: 0, width: thickness, height: 100))
        bar.scroll = scroll
        bar.scrollerStyle = .overlay
        bar.isEnabled = true
        bar.isHidden = true
        bar.target = bar
        bar.action = #selector(dragged)
        scroll.addSubview(bar)
        let (clip, center) = (scroll.contentView, NotificationCenter.default)
        (clip.postsBoundsChangedNotifications, clip.postsFrameChangedNotifications) = (true, true)
        center.addObserver(bar, selector: #selector(follow), name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(bar, selector: #selector(follow), name: NSView.frameDidChangeNotification, object: clip)
    }

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    @objc private func follow() {
        guard let scroll, let document = scroll.documentView else { return }
        let (seen, whole) = (scroll.contentView.bounds, document.frame.height)
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        guard whole > seen.height + 1 else { return isHidden = true }
        frame = NSRect(x: scroll.bounds.width - Self.thickness, y: Self.top, width: Self.thickness, height: scroll.bounds.height - Self.top - 4)
        knobProportion = seen.height / whole
        doubleValue = seen.minY / (whole - seen.height)
        (isHidden, alphaValue) = (false, 1)
        if NSScroller.preferredScrollerStyle == .overlay { perform(#selector(fade), with: nil, afterDelay: 0.8) }
    }

    @objc private func fade() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            // Scrolling may have started again in the meantime.
            MainActor.assumeIsolated { if let self, self.alphaValue == 0 { self.isHidden = true } }
        }
    }

    @objc private func dragged() {
        guard let scroll, let document = scroll.documentView else { return }
        let page = scroll.contentView.bounds.height
        let end = max(document.frame.height - page, 0)
        let now = scroll.contentView.bounds.minY
        let y = switch hitPart {
        case .decrementPage: now - page
        case .incrementPage: now + page
        default: doubleValue * end
        }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(y, 0), end)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}
