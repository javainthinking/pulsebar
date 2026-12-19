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

/// Where the panel lives, stored relative to a display rather than as a global
/// point: global coordinates shift whenever displays are plugged in, unplugged or
/// rearranged, so a saved absolute point can land in the middle of another screen.
/// The panel's top-right corner is kept at `dx`/`dy` points from the nearest
/// horizontal / vertical edge of the display's visible frame.
struct PanelPlacement: Codable, Equatable {
    var display: String?      // display UUID; nil = the primary (menu-bar) display
    var fromRight = true      // dx measured from the right edge (else from the left)
    var fromTop = true        // dy measured from the top edge (else from the bottom)
    var dx: CGFloat
    var dy: CGFloat
}

/// Keeps the panel's top-right corner pinned (default: the screen's top-right),
/// so collapsing to the pill shrinks toward the corner instead of the bottom-left.
@MainActor
final class PanelController {
    private let model: AppModel
    private let panel: FloatingPanel
    private var size = CGSize(width: 318, height: 200)
    private var placement: PanelPlacement
    private var anchor = NSPoint.zero    // top-right corner, global screen coordinates
    private var dragStartMouse = NSPoint.zero
    private var dragStartAnchor = NSPoint.zero
    private static let margin: CGFloat = 8
    private static let placementKey = "panelPlacement"
    private static let legacyAnchorKey = "anchorTopRight"

    init(model: AppModel) {
        self.model = model
        panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        UserDefaults.standard.removeObject(forKey: Self.legacyAnchorKey)
        placement = Self.savedPlacement() ?? Self.defaultPlacement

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
        relayout()
        panel.orderFrontRegardless()

        // Display plugged in / unplugged / rearranged / resolution changed, or the
        // Dock / menu bar changed the visible frame: re-place on the right display.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        }
    }

    /// Recompute the global anchor from the display-relative placement.
    private func relayout() {
        let screen = Self.screen(for: placement.display)
        let f = screen.visibleFrame
        anchor = NSPoint(x: placement.fromRight ? f.maxX - placement.dx : f.minX + placement.dx,
                         y: placement.fromTop ? f.maxY - placement.dy : f.minY + placement.dy)
        anchor = clamped(anchor, in: f)
        apply()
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
        relayout()   // expanding near an edge must not push the card off-screen
    }

    /// Keep the whole panel inside the visible frame.
    private func clamped(_ p: NSPoint, in f: NSRect) -> NSPoint {
        let w = min(size.width, f.width), h = min(size.height, f.height)
        return NSPoint(x: min(max(p.x, f.minX + w), f.maxX),
                       y: min(max(p.y, f.minY + h), f.maxY))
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
        // Attach to whichever display the panel was dropped on, measured from its nearest edges.
        let center = NSPoint(x: anchor.x - size.width / 2, y: anchor.y - size.height / 2)
        let screen = NSScreen.screens.first { $0.frame.contains(center) }
            ?? NSScreen.screens.first { $0.frame.contains(NSPoint(x: anchor.x - 20, y: anchor.y - 10)) }
            ?? NSScreen.screens.first!
        let f = screen.visibleFrame
        anchor = clamped(anchor, in: f)
        let fromRight = (f.maxX - anchor.x) <= (anchor.x - size.width - f.minX)
        let fromTop = (f.maxY - anchor.y) <= (anchor.y - size.height - f.minY)
        placement = PanelPlacement(
            display: Self.uuid(of: screen),
            fromRight: fromRight, fromTop: fromTop,
            dx: fromRight ? f.maxX - anchor.x : anchor.x - f.minX,
            dy: fromTop ? f.maxY - anchor.y : anchor.y - f.minY)
        if let data = try? JSONEncoder().encode(placement) {
            UserDefaults.standard.set(data, forKey: Self.placementKey)
        }
        relayout()
    }

    private func resetPosition() {
        placement = Self.defaultPlacement
        UserDefaults.standard.removeObject(forKey: Self.placementKey)
        relayout()
    }

    /// Top-right of the primary (menu-bar) display.
    private static var defaultPlacement: PanelPlacement {
        PanelPlacement(display: nil, dx: margin, dy: margin)
    }

    private static func savedPlacement() -> PanelPlacement? {
        guard let data = UserDefaults.standard.data(forKey: placementKey) else { return nil }
        return try? JSONDecoder().decode(PanelPlacement.self, from: data)
    }

    /// The saved display if it's connected, else the primary (menu-bar) display.
    /// The saved display is remembered, so the panel moves back when it's reconnected.
    private static func screen(for id: String?) -> NSScreen {
        if let id, let s = NSScreen.screens.first(where: { uuid(of: $0) == id }) { return s }
        return NSScreen.screens.first ?? NSScreen.main!
    }

    private static func uuid(of screen: NSScreen) -> String? {
        guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let u = CGDisplayCreateUUIDFromDisplayID(n.uint32Value)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, u) as String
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
