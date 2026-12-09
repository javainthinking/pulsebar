import AppKit
import SwiftUI

/// Borderless panel that floats above other windows on every Space (and over
/// full-screen apps) without stealing focus from the app you're using.
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// NSHostingView that reports whenever the SwiftUI content wants a different size
/// (expand / collapse, a new history row, a disk mounted …).
final class SizingHostingView<Content: View>: NSHostingView<Content> {
    var onFittingSizeChange: ((CGSize) -> Void)?
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onFittingSizeChange?(self.fittingSize)
        }
    }
}

/// Keeps the panel's top-right corner pinned (default: the screen's top-right),
/// so collapsing to the pill shrinks toward the corner instead of the bottom-left.
@MainActor
final class PanelController {
    private let model: AppModel
    private let panel: FloatingPanel
    private var size = CGSize(width: 318, height: 200)
    private var anchor: NSPoint          // top-right corner, screen coordinates
    private var dragStartMouse = NSPoint.zero
    private var dragStartAnchor = NSPoint.zero
    private static let margin: CGFloat = 8
    private static let anchorKey = "anchorTopRight"

    init(model: AppModel) {
        self.model = model
        panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        anchor = Self.savedAnchor() ?? Self.defaultAnchor()

        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false   // dragging is handled by the views (WindowDrag)

        let actions = PanelActions(
            beginDrag: { [weak self] in self?.beginDrag() },
            drag: { [weak self] in self?.drag() },
            endDrag: { [weak self] in self?.endDrag() },
            resetPosition: { [weak self] in self?.resetPosition() })
        let host = SizingHostingView(rootView: RootView(model: model, actions: actions))
        host.sizingOptions = [.intrinsicContentSize]
        host.onFittingSizeChange = { [weak self] in self?.resize(to: $0) }
        panel.contentView = host
        size = host.fittingSize
        apply()
        panel.orderFrontRegardless()

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepOnScreen() }
        }
    }

    private func apply() {
        guard size.width > 0, size.height > 0 else { return }
        panel.setFrame(NSRect(x: anchor.x - size.width, y: anchor.y - size.height,
                              width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }

    private func resize(to newSize: CGSize) {
        guard newSize != size, newSize.width > 0 else { return }
        size = newSize
        apply()
    }

    private func beginDrag() {
        dragStartMouse = NSEvent.mouseLocation
        dragStartAnchor = anchor
    }

    private func drag() {
        let m = NSEvent.mouseLocation
        anchor = NSPoint(x: dragStartAnchor.x + m.x - dragStartMouse.x,
                         y: dragStartAnchor.y + m.y - dragStartMouse.y)
        apply()
    }

    private func endDrag() {
        UserDefaults.standard.set([anchor.x, anchor.y], forKey: Self.anchorKey)
    }

    private func resetPosition() {
        anchor = Self.defaultAnchor()
        UserDefaults.standard.removeObject(forKey: Self.anchorKey)
        apply()
    }

    /// A display was unplugged or rearranged: snap back if we'd be off-screen.
    private func keepOnScreen() {
        if !Self.isOnScreen(anchor) { resetPosition() }
    }

    private static func defaultAnchor() -> NSPoint {
        let f = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: f.maxX - margin, y: f.maxY - margin)
    }

    private static func savedAnchor() -> NSPoint? {
        guard let a = UserDefaults.standard.array(forKey: anchorKey) as? [Double], a.count == 2 else { return nil }
        let p = NSPoint(x: a[0], y: a[1])
        return isOnScreen(p) ? p : nil
    }

    private static func isOnScreen(_ p: NSPoint) -> Bool {
        // The pill (~90×36) must be reachable: test a point just inside the corner.
        let probe = NSPoint(x: p.x - 20, y: p.y - 10)
        return NSScreen.screens.contains { $0.frame.contains(probe) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel!
    private var controller: PanelController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        model = AppModel()
        controller = PanelController(model: model)
        model.start()
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)   // no Dock icon, no menu-bar item
    app.run()
}
