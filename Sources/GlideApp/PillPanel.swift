import AppKit
import SwiftUI

/// Borderless, non-activating panel that can become key.
///
/// AppKit's stock `NSPanel` returns `canBecomeKey == false` when the style mask
/// is `.borderless`, so `makeKey()` is a no-op and SwiftUI never sees a click:
/// an inactive window discards the mouse-down unless the hit view accepts the
/// first mouse *and* the window can actually become key. `.nonactivatingPanel`
/// still keeps Glide from activating, so the frontmost app stays frontmost.
@MainActor
final class GlidePillPanel: NSPanel {
    /// While the command field is expanded, clicks may leave the panel key so
    /// typing works. While collapsed, a click is delivered and key status is
    /// given back on mouse-up so the panel does not eat the keyboard.
    var remainsKeyAfterClick = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        // Become key *before* delivery. Otherwise the first click in an inactive
        // panel is consumed as a failed activation and buttons never fire.
        if event.type == .leftMouseDown, !isKeyWindow {
            makeKey()
        }
        super.sendEvent(event)
        guard event.type == .leftMouseUp else { return }
        // SwiftUI button and tap actions run inside `super.sendEvent` (or on the
        // next main-actor turn). Defer the resign so an expand click can set
        // `remainsKeyAfterClick` before we decide.
        Task { @MainActor [weak self] in
            guard let self, self.isKeyWindow, !self.remainsKeyAfterClick else { return }
            if self.firstResponder is NSText { return }
            self.resignKey()
        }
    }
}

/// Hosting view that delivers clicks to SwiftUI instead of letting AppKit treat
/// the transparent pill as a window-drag background.
///
/// `mouseDownCanMoveWindow` is false and the panel is not movable by its
/// background, so mouse-downs reach buttons and the text field. A drag is
/// recognized only after a few points, in screen coordinates (the window
/// follows the pointer, so a view-relative delta stays near zero). Native
/// controls — the command field and bordered approval buttons — never drag.
@MainActor
final class GlidePillHostingView<Content: View>: NSHostingView<Content> {
    /// Called at mouse-down, before this gesture can become a drag, so a
    /// previous drag's suppress flag cannot swallow this click.
    var onGestureBegan: (() -> Void)?
    /// Called once a drag passes the click threshold, before mouse-up, so a
    /// drag is not also treated as a tap on the pill chrome.
    var onChromeDrag: (() -> Void)?

    private let dragThreshold: CGFloat = 4
    private var downMouse: NSPoint?
    private var downOrigin: NSPoint?
    private var dragFromControl = false
    private var didDrag = false

    // `required` implies `override` for NSHostingView's required initializer.
    required init(rootView: Content) {
        super.init(rootView: rootView)
    }

    // NSHostingView declares this as `required dynamic`. The class is already
    // `@MainActor`, so this initializer is main-actor isolated too.
    required dynamic init?(coder: NSCoder) {
        fatalError("GlidePillHostingView is created in code")
    }

    /// `NSView` returns true for non-opaque views. Combined with
    /// `isMovableByWindowBackground`, that steals every mouse-down before
    /// SwiftUI buttons and tap gestures see it.
    override var mouseDownCanMoveWindow: Bool { false }

    /// Accessory apps are not active, so every click is a "first mouse".
    /// Accept it or the click only tries (and fails) to activate the window.
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onGestureBegan?()
        downMouse = NSEvent.mouseLocation
        downOrigin = window?.frame.origin
        dragFromControl = hitIsNativeControl(event)
        didDrag = false
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        super.mouseDragged(with: event)
        guard !dragFromControl, let startMouse = downMouse, let startOrigin = downOrigin, let window else { return }
        let mouse = NSEvent.mouseLocation
        let dx = mouse.x - startMouse.x
        let dy = mouse.y - startMouse.y
        guard (dx * dx + dy * dy).squareRoot() >= dragThreshold else { return }
        if !didDrag {
            didDrag = true
            onChromeDrag?()
        }
        window.setFrameOrigin(NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        downMouse = nil
        downOrigin = nil
        dragFromControl = false
        didDrag = false
    }

    private func hitIsNativeControl(_ event: NSEvent) -> Bool {
        let local = convert(event.locationInWindow, from: nil)
        let hit = deepestSubview(of: self, containing: local)
        var current: NSView? = hit
        while let candidate = current, candidate !== self {
            if candidate is NSControl || candidate is NSText {
                return true
            }
            current = candidate.superview
        }
        return false
    }

    private func deepestSubview(of parent: NSView, containing point: NSPoint) -> NSView {
        for subview in parent.subviews.reversed() {
            guard !subview.isHidden, subview.alphaValue > 0.01 else { continue }
            let local = subview.convert(point, from: parent)
            guard subview.bounds.contains(local) else { continue }
            return deepestSubview(of: subview, containing: local)
        }
        return parent
    }
}
