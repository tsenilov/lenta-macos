import AppKit
import SwiftUI
import LentaCore

/// Style only the enclosing SwiftUI scroll view, preserving native hit testing,
/// accessibility, wheel handling and ScrollViewReader/card drag behavior.
struct ThinScrollbars: NSViewRepresentable {
    var horizontalWheel = false
    var identifier: String? = nil
    var mouse: MouseScrollController? = nil
    func makeNSView(context: Context) -> ScrollbarStyleAnchor {
        let view = ScrollbarStyleAnchor()
        configure(view)
        return view
    }
    func updateNSView(_ view: ScrollbarStyleAnchor, context: Context) { configure(view) }
    private func configure(_ view: ScrollbarStyleAnchor) {
        view.horizontalWheel = horizontalWheel
        view.scrollIdentifier = identifier
        view.mouse = mouse
        view.applyStyle()
    }
}
final class ScrollbarStyleAnchor: NSView {
    var horizontalWheel = false
    var scrollIdentifier: String?
    weak var mouse: MouseScrollController?
    private var wheelMonitor: Any?
    private var stylePending = false
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        if window != nil {
            center.addObserver(self, selector: #selector(scrollerPreferenceChanged),
                               name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        }
        applyStyle()
    }
    override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); applyStyle() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyStyle() }
    @objc private func scrollerPreferenceChanged() { applyStyle() }
    deinit { if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) } }

    private func configureWheelMonitor() {
        if (horizontalWheel || mouse != nil) && window != nil {
            guard wheelMonitor == nil else { return }
            wheelMonitor = NSEvent.addLocalMonitorForEvents(matching:.scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      self.needsLocalWheelRouting, let scroll = self.enclosingScrollView,
                      scroll.contentView.bounds.contains(scroll.contentView.convert(event.locationInWindow, from: nil)) else { return event }
                return self.routeWheel(event, in: scroll)
            }
        } else if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor); self.wheelMonitor = nil }
    }

    // Keep observing while attached so a preference change takes effect on
    // the next event, even without a SwiftUI refresh of the scroll view.
    var needsLocalWheelRouting: Bool {
        horizontalWheel || (mouse?.reverse == true && mouse?.handlesLocalWheel == true)
    }

    private func routeWheel(_ event: NSEvent, in scroll: NSScrollView) -> NSEvent? {
        guard let root = event.window?.contentView else { return event }
        let point = root.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let hit = root.hitTest(point), ((hit as? NSScrollView) ?? hit.enclosingScrollView) === scroll else { return event }
        let reversed = mouse?.handlesLocalWheel == true && mouse?.reverse == true ? Self.reversedWheel(event) : nil
        if horizontalWheel, Self.scrollWheelHorizontally(reversed ?? event, in: scroll) { return nil }
        guard let reversed else { return event }
        // The reconstructed event has Quartz deltas but no AppKit window. The
        // viewport has already been checked, so preserve AppKit's line scaling.
        scroll.scrollWheel(with: reversed)
        return nil
    }

    static func reversedWheel(_ event: NSEvent) -> NSEvent? {
        guard event.type == .scrollWheel, let cg = event.cgEvent, let copy = cg.copy(),
              ScrollPolicy.handles(enabled: true,
                  continuous: cg.getIntegerValueField(.scrollWheelEventIsContinuous) != 0,
                  phase: cg.getIntegerValueField(.scrollWheelEventScrollPhase),
                  momentum: cg.getIntegerValueField(.scrollWheelEventMomentumPhase),
                  synthetic: cg.getIntegerValueField(.eventSourceUserData) == MouseScrollController.marker,
                  excluded: false, zoomModifier: !cg.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty,
                  scrollCount: cg.getIntegerValueField(.scrollWheelEventScrollCount)) else { return nil }
        MouseScrollController.reverseEvent(copy)
        return NSEvent(cgEvent: copy)
    }
    /// Only discrete mouse-wheel input (or our own smoothed wheel frames) is
    /// remapped, only inside the card viewport. Trackpad axes remain native.
    @discardableResult static func scrollWheelHorizontally(_ event:NSEvent, in scroll:NSScrollView) -> Bool {
        guard event.type == .scrollWheel else { return false }
        let cg = event.cgEvent
        let ownSmoothWheel = cg?.getIntegerValueField(.eventSourceUserData) == MouseScrollController.marker
        guard !event.hasPreciseScrollingDeltas || ownSmoothWheel,
              event.phase.isEmpty, event.momentumPhase.isEmpty,
              (cg?.getIntegerValueField(.scrollWheelEventScrollCount) ?? 0) == 0,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              event.scrollingDeltaX == 0, event.scrollingDeltaY.isFinite, event.scrollingDeltaY != 0,
              let document = scroll.documentView, document.bounds.width > scroll.contentView.bounds.width else { return false }
        let clip = scroll.contentView
        var proposed = clip.bounds
        proposed.origin.x -= event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 18)
        clip.scroll(to:clip.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(clip); scroll.flashScrollers()
        return true
    }
    func applyStyle() {
        configureWheelMonitor()
        guard !stylePending else { return }
        stylePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stylePending = false
            guard let scroll = self.enclosingScrollView else { return }
            // AppKit reapplies its preferred style when a pointing device or
            // appearance changes. This pass runs after that synchronous update.
            let alwaysVisible = UserDefaults.standard.string(forKey: "AppleShowScrollBars") == "Always"
            Self.applyStyle(to: scroll, alwaysVisible: alwaysVisible)
            if let identifier = self.scrollIdentifier, scroll.identifier?.rawValue != identifier {
                scroll.identifier = NSUserInterfaceItemIdentifier(identifier)
            }
        }
    }

    static func applyStyle(to scroll: NSScrollView, alwaysVisible: Bool) {
        // Compare the live AppKit properties. A cached preference misses a
        // replacement scroller, while rewriting the style can retile the view.
        let style: NSScroller.Style = alwaysVisible ? .legacy : .overlay
        if scroll.scrollerStyle != style { scroll.scrollerStyle = style }
        let autohide = !alwaysVisible
        if scroll.autohidesScrollers != autohide { scroll.autohidesScrollers = autohide }
        if scroll.drawsBackground { scroll.drawsBackground = false }
        if scroll.contentView.drawsBackground { scroll.contentView.drawsBackground = false }
        if let vertical = scroll.verticalScroller, vertical.controlSize != .small { vertical.controlSize = .small }
        if let horizontal = scroll.horizontalScroller, horizontal.controlSize != .small { horizontal.controlSize = .small }
    }
}
