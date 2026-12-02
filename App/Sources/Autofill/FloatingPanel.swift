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

    /// Near the top of the screen, resizing with its content. The content keeps its ideal size and the panel follows it
    /// one run loop later. Letting the hosting view size the window instead (`preferredContentSize`) recursed until the
    /// stack overflowed when the content changed height while the panel came up (e.g. right after a Touch ID unlock).
    func showCentered(_ view: some View) {
        let panel = panel
        let fitted = view.fixedSize().onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            DispatchQueue.main.async {
                let f = panel.frame
                guard panel.isVisible, abs(f.width - size.width) > 0.5 || abs(f.height - size.height) > 0.5 else { return }
                panel.setFrame(CGRect(x: f.midX - size.width / 2, y: f.maxY - size.height, width: size.width, height: size.height), display: true)
            }
        }
        let host = NSHostingView(rootView: AnyView(fitted))
        host.sizingOptions = []
        panel.contentView = host
        let size = host.fittingSize
        let vis = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        let top = vis.maxY - vis.height * 0.12
        panel.setFrame(CGRect(x: vis.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height), display: true)
        CaptureGuard.apply(panel)
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() { panel.orderOut(nil) }
}
