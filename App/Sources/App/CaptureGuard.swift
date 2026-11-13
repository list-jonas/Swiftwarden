import AppKit

/// Keeps Swiftwarden's windows out of screenshots, screen recordings and screen sharing when the user asks for it.
@MainActor
enum CaptureGuard {
    static var hidden: Bool { Prefs.d.bool(forKey: Prefs.hideFromCapture) }

    static func apply(_ w: NSWindow) {
        let want: NSWindow.SharingType = hidden ? .none : .readOnly
        if w.sharingType != want { w.sharingType = want }
    }

    static func applyAll() { NSApp.windows.forEach(apply) }
}
