import AppKit
import SwiftUI

final class KeyablePanel: NSPanel {
    var keyable = false
    override var canBecomeKey: Bool { keyable }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class FloatingPanel {
    private let panel: KeyablePanel

    init(canKey: Bool, level: NSWindow.Level = .popUpMenu) {
        panel = KeyablePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.keyable = canKey
        panel.isFloatingPanel = true
        panel.level = level
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.becomesKeyOnlyIfNeeded = !canKey
        panel.isReleasedWhenClosed = false
    }

    var visible: Bool { panel.isVisible }

    func show(_ view: some View, near field: CGRect, key: Bool = false) {
        let host = NSHostingView(rootView: AnyView(view))
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        panel.contentView = host
        let screen = NSScreen.screens.first { $0.frame.intersects(field) } ?? NSScreen.main
        let vis = screen?.visibleFrame ?? .zero
        var origin = CGPoint(x: field.minX, y: field.minY - size.height - 6)
        if origin.y < vis.minY { origin.y = field.maxY + 6 }
        origin.x = min(max(origin.x, vis.minX + 4), vis.maxX - size.width - 4)
        origin.y = min(max(origin.y, vis.minY + 4), vis.maxY - size.height - 4)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        CaptureGuard.apply(panel)
        if key { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
    }

    /// Near the top of the screen, resizing with its content.
    func showCentered(_ view: some View) {
        let host = NSHostingController(rootView: AnyView(view))
        host.sizingOptions = [.preferredContentSize]
        panel.contentViewController = host
        let size = host.view.fittingSize
        let vis = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        let top = vis.maxY - vis.height * 0.12
        panel.setFrame(CGRect(x: vis.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height), display: true)
        CaptureGuard.apply(panel)
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() { panel.orderOut(nil) }
}
