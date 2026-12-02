import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import SwiftwardenCore

/// Fills an approved login into the browser tab that shows its sign-in page, submits it and checks that the page moved on.
/// The agent only learns whether it worked. Values go only into the top-level page (never embedded frames) of a
/// signature-verified browser whose own reported address matches the item, passwords only into protected fields,
/// and nothing goes through the clipboard. If the sign-in doesn't go through, the fields are cleared again.
@MainActor
enum AgentSignIn {
    struct Field: Equatable {
        let kind: FieldKind
        let secure: Bool
    }

    enum Slot: Equatable { case username, password, code }

    struct Page {
        let app: NSRunningApplication
        let window: AXUIElement
        let area: AXUIElement
        let url: String
    }

    private static var busy = false

    static func run(_ c: Cipher, website: String?) async -> Result<String, AgentError> {
        guard AXIsProcessTrusted() else {
            return .failure(AgentError("accessibility", "Swiftwarden needs Accessibility access to sign in. Ask the user to allow it in System Settings → Privacy & Security → Accessibility."))
        }
        while busy { try? await Task.sleep(for: .milliseconds(150)) }
        busy = true
        defer { busy = false }
        let def = UriMatch(rawValue: Prefs.d.integer(forKey: Prefs.defaultUriMatch)) ?? .domain
        AutofillController.shared.beginAgentFill()
        defer { AutofillController.shared.endAgentFill() }
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: perform(c, website: website, defaultMatch: def))
            }
        }
    }

    nonisolated private static func perform(_ c: Cipher, website: String?, defaultMatch: UriMatch) -> Result<String, AgentError> {
        guard let page = pages().first(where: { pageMatches(c, page: $0.url, website: website, defaultMatch: defaultMatch) }) else {
            let sites = (c.login?.uris ?? []).compactMap { $0.uri.flatMap(URLMatcher.host(of:)) }
            return .failure(AgentError("noPage", "No browser tab shows a sign-in page for \(sites.isEmpty ? c.displayName : sites.joined(separator: ", ")). Open the sign-in page so it is the active tab of a browser window, then call sign_in again. If you drive your own browser (Playwright, a headless or test browser, an in-app preview), Swiftwarden can't fill it: call get_login instead."))
        }
        guard isSecureEnough(c, page.url) else {
            return .failure(AgentError("insecure", "The page \(page.url) isn't served over HTTPS, so Swiftwarden won't fill the password there."))
        }
        let window = AX.rawFrame(page.window)
        let inputs = topLevelInputs(page.area).filter { AX.isVisible($0, in: window) && !AX.isSearch($0) }
        let fields = inputs.map { Field(kind: AX.isSecure($0) ? .password : AX.kind($0), secure: AX.isSecure($0)) }
        let user = c.login?.username ?? "", pass = c.canViewPassword ? (c.login?.password ?? "") : ""
        let host = URLMatcher.host(of: page.url) ?? page.url
        let code = c.login?.totp.flatMap { TOTP($0)?.code() } ?? ""
        let plan = plan(fields, hasUser: !user.isEmpty, hasPassword: !pass.isEmpty, hasCode: !code.isEmpty)
            .map { i, slot in (inputs[i], slot, slot == .username ? user : slot == .password ? pass : code) }
        guard !plan.isEmpty else {
            let plainPassword = fields.contains { !$0.secure && $0.kind == .password }
            return .failure(AgentError("noFields", plainPassword
                ? "The password field on \(host) isn't a protected password field, so Swiftwarden won't fill it."
                : "No username, password or verification code field was found on \(host). Wait until the sign-in form is visible, then try again."))
        }
        switch fill(page, plan) {
        case let .failure(e): return .failure(e)
        case let .success(filled):
            let who = user.isEmpty ? c.displayName : "\(c.displayName) (\(user))"
            if filled == [.username] {
                return .success("Entered the username for \(who) on \(host) and continued. If the site now asks for the password or a verification code, call sign_in again with the same item_id.")
            }
            if filled == [.code] { return .success("Entered the verification code for \(who) on \(host) and submitted it.") }
            return .success("Filled and submitted the form on \(host) as \(who), and the page moved on. If the site asks for a verification code, call sign_in again with the same item_id.")
        }
    }

    // MARK: Decisions

    /// Which input receives what. Passwords only go into secure fields: the first one, or both of exactly two
    /// (a sign-up form with a confirmation field). Usernames go into the field before the password.
    nonisolated static func plan(_ fields: [Field], hasUser: Bool, hasPassword: Bool, hasCode: Bool) -> [(Int, Slot)] {
        var out: [(Int, Slot)] = []
        let secure = fields.indices.filter { fields[$0].secure }
        let pw = secure.first
        if hasPassword {
            out += (secure.count == 2 ? secure : Array(secure.prefix(1))).map { ($0, .password) }
        }
        if hasUser {
            let named = fields.indices.first { i in !fields[i].secure && [.username, .email].contains(fields[i].kind) && (pw.map { i < $0 } ?? true) }
            let before = pw.flatMap { p in fields[..<p].lastIndex { !$0.secure && ![.totp, .pin].contains($0.kind) && !$0.kind.isCard } }
            if let u = named ?? before { out.append((u, .username)) }
        }
        if hasCode, let t = fields.firstIndex(where: { !$0.secure && $0.kind == .totp }), !out.contains(where: { $0.0 == t }) {
            out.append((t, .code))
        }
        return out.sorted { $0.0 < $1.0 }
    }

    /// The page must match one of the item's saved websites, and the site the agent named if it named one.
    nonisolated static func pageMatches(_ c: Cipher, page: String, website: String?, defaultMatch: UriMatch) -> Bool {
        guard c.type == .login, (c.login?.uris ?? []).contains(where: { URLMatcher.matches($0, url: page, defaultMatch: defaultMatch) }) else { return false }
        guard let w = website.flatMap(AutofillController.normalizedURL), let wanted = URLMatcher.host(of: w) else { return true }
        guard let actual = URLMatcher.host(of: page) else { return false }
        return URLMatcher.baseDomain(wanted) == URLMatcher.baseDomain(actual)
    }

    nonisolated static func isSecureEnough(_ c: Cipher, _ page: String) -> Bool {
        guard page.lowercased().hasPrefix("http://"), let host = URLMatcher.host(of: page) else { return true }
        return (c.login?.uris ?? []).contains { u in
            let raw = (u.uri ?? "").lowercased()
            return raw.hasPrefix("http://") && URLMatcher.host(of: raw) == host
        }
    }

    // MARK: Browser windows

    nonisolated static func pages() -> [Page] {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let apps = NSWorkspace.shared.runningApplications
            .filter { AutofillPolicy.isBrowser($0.bundleIdentifier) && AutofillPolicy.allowsApp($0.bundleIdentifier) && AppIdentity.isVerifiedBrowser($0) }
            .sorted { ($0.processIdentifier == front ? 0 : 1) < ($1.processIdentifier == front ? 0 : 1) }
        var out: [Page] = []
        for app in apps {
            let appEl = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(appEl, 1.5)
            if !(app.bundleIdentifier ?? "").hasPrefix("com.apple.") {
                AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            }
            var windows = ((AX.raw(appEl, kAXWindowsAttribute) as? [AnyObject]) ?? [])
                .compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
            if let focused = AX.element(appEl, kAXFocusedWindowAttribute), let i = windows.firstIndex(where: { CFEqual($0, focused) }) {
                windows.insert(windows.remove(at: i), at: 0)
            }
            for w in windows {
                guard let area = webArea(in: w), let url = url(of: area) else { continue }
                out.append(Page(app: app, window: w, area: area, url: url))
            }
        }
        return out
    }

    nonisolated static func webArea(in window: AXUIElement) -> AXUIElement? {
        var queue = [window]
        var visited = 0
        while !queue.isEmpty, visited < 1500 {
            let e = queue.removeFirst()
            visited += 1
            if AX.string(e, kAXRoleAttribute) == "AXWebArea" {
                if let f = AX.rawFrame(e), f.width > 50, f.height > 50 { return e }
                continue
            }
            queue += AX.children(e)
        }
        return nil
    }

    /// Only the address the page itself reports. Never the address bar: its text can be edited without navigating.
    nonisolated static func url(of area: AXUIElement) -> String? {
        guard let u = AX.url(area) else { return nil }
        let l = u.lowercased()
        return l.hasPrefix("https://") || l.hasPrefix("http://") ? u : nil
    }

    /// Text inputs of the page itself, not of frames embedded in it, which can come from other sites.
    nonisolated static func topLevelInputs(_ area: AXUIElement, limit: Int = 4000) -> [AXUIElement] {
        var out: [AXUIElement] = []
        var stack = AX.children(area).reversed() as [AXUIElement]
        var visited = 0
        while let el = stack.popLast(), visited < limit {
            visited += 1
            if AX.string(el, kAXRoleAttribute) == "AXWebArea" { continue }
            if AX.isTextInput(el) { out.append(el); continue }
            stack.append(contentsOf: AX.children(el).reversed())
        }
        return out
    }

    // MARK: Filling (background thread)

    nonisolated private static func fill(_ page: Page, _ plan: [(AXUIElement, Slot, String)]) -> Result<Set<Slot>, AgentError> {
        let pid = page.app.processIdentifier
        func inFront() -> Bool {
            guard Filler.frontPid() == pid, let w = AX.element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute) else { return false }
            return CFEqual(w, page.window)
        }
        func samePage() -> Bool { currentURL(page) == page.url }
        func fail(_ code: String, _ msg: String) -> Result<Set<Slot>, AgentError> {
            let cleared = clear(plan, page, inFront)
            return .failure(AgentError(code, msg + (cleared ? " The fields were cleared." : " Swiftwarden couldn't clear every field, so the user should check the page.")))
        }
        Filler.waitForModifiersReleased()
        page.app.activate()
        AXUIElementPerformAction(page.window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(page.window, kAXMainAttribute as CFString, kCFBooleanTrue)
        guard Filler.waitFront(pid) else { return .failure(AgentError("failed", "The browser didn't come to the front, so nothing was filled.")) }
        for _ in 0 ..< 25 where !inFront() { usleep(40000) }
        guard inFront(), samePage() else { return .failure(AgentError("pageChanged", "The browser window or page changed before filling. Nothing was filled.")) }
        for (el, _, text) in plan {
            guard inFront(), samePage() else { return fail("interrupted", "Another window or page came to the front while filling.") }
            Filler.set(text, on: el, method: "type")
        }
        guard plan.allSatisfy({ Filler.matches($0.0, $0.2) }) else { return fail("failed", "The page didn't accept the typed values.") }
        guard inFront(), samePage() else { return fail("interrupted", "The window or page changed while filling.") }
        if let last = plan.last?.0, Filler.focus(last), inFront() { Filler.key(UInt16(kVK_Return)) }
        let onlyUser = plan.allSatisfy { $0.1 == .username }
        for _ in 0 ..< 40 {
            usleep(250_000)
            if !samePage() || plan.contains(where: { gone($0.0, page) }) { return .success(Set(plan.map(\.1))) }
            if onlyUser, topLevelInputs(page.area).contains(where: { AX.isSecure($0) && AX.isVisible($0, in: AX.rawFrame(page.window)) }) {
                return .success(Set(plan.map(\.1)))
            }
        }
        return fail("notAccepted", "The form was submitted but the page didn't move on, so the site probably rejected the sign-in or wants something else. Look at the page to see why.")
    }

    nonisolated private static func currentURL(_ page: Page) -> String? {
        webArea(in: page.window).flatMap(url(of:))
    }

    nonisolated private static func gone(_ el: AXUIElement, _ page: Page) -> Bool {
        AX.string(el, kAXRoleAttribute) == nil || !AX.isVisible(el, in: AX.rawFrame(page.window))
    }

    /// Empties the filled fields. Keystrokes only go out while the browser window is in front and the field has focus.
    nonisolated private static func clear(_ plan: [(AXUIElement, Slot, String)], _ page: Page, _ inFront: () -> Bool) -> Bool {
        var ok = true
        for (el, _, _) in plan where AX.string(el, kAXRoleAttribute) != nil {
            if !AX.isSecure(el), AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, "" as CFString) == .success,
               (AX.string(el, kAXValueAttribute) ?? "").isEmpty { continue }
            guard inFront(), Filler.focus(el), inFront(), Filler.isFocused(el) else { ok = false; continue }
            Filler.key(UInt16(kVK_ANSI_A), flags: .maskCommand)
            Filler.key(UInt16(kVK_Delete))
            usleep(60000)
            if !(AX.string(el, kAXValueAttribute) ?? "").isEmpty { ok = false }
        }
        return ok
    }
}
