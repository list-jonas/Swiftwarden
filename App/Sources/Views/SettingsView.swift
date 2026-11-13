import ServiceManagement
import SwiftUI
import SwiftwardenCore
import UniformTypeIdentifiers

struct SettingsView: View {
    @AppStorage(Prefs.settingsTab) private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }.tag("general")
            SidebarSettings().tabItem { Label("Sidebar", systemImage: "sidebar.left") }.tag("sidebar")
            SecuritySettings().tabItem { Label("Security", systemImage: "lock") }.tag("security")
            AutofillSettings().tabItem { Label("Autofill", systemImage: "rectangle.and.pencil.and.ellipsis") }.tag("autofill")
            AgentSettings().tabItem { Label("Agents", systemImage: "sparkles") }.tag("agents")
            AccountSettings().tabItem { Label("Account", systemImage: "person.crop.circle") }.tag("account")
        }
        .frame(width: 520)
        .frame(minHeight: 420)
    }
}

struct GeneralSettings: View {
    @AppStorage(Prefs.showIcons) private var showIcons = true
    @AppStorage(Prefs.menuBarIcon) private var menuBar = true
    @AppStorage(Prefs.clearClipboard) private var clear = 30
    @AppStorage(Prefs.appearance) private var appearance = "system"
    @AppStorage(Prefs.defaultUriMatch) private var match = 0
    @AppStorage(Prefs.syncMinutes) private var syncMinutes = 5
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { launchAtLogin = !on }
                }
            Toggle("Show menu bar icon", isOn: $menuBar)
            Toggle("Show website icons", isOn: $showIcons)
            Picker("Clear clipboard", selection: $clear) {
                Text("Never").tag(0)
                ForEach([10, 20, 30, 60, 120, 300], id: \.self) { Text($0 < 60 ? "\($0) seconds" : "\($0 / 60) minute\($0 > 60 ? "s" : "")").tag($0) }
            }
            Picker("Appearance", selection: $appearance) {
                Text("System").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark")
            }
            .onChange(of: appearance) { _, v in applyAppearance(v) }
            Picker("Default URI match detection", selection: $match) {
                ForEach(UriMatch.allCases.filter { $0 != .never }, id: \.self) { Text($0.label).tag($0.rawValue) }
            }
            Picker("Sync automatically", selection: $syncMinutes) {
                Text("Every 5 minutes").tag(5)
                Text("Every 15 minutes").tag(15)
                Text("Every hour").tag(60)
                Text("Only when unlocking or on request").tag(0)
            }
        }
        .formStyle(.grouped)
    }
}

/// A binding whose changes in the less strict direction need the owner's Touch ID or Mac password first,
/// so someone at an unlocked Mac (or an agent controlling the screen) can't quietly weaken security settings.
func ownerGuarded<T>(_ value: Binding<T>, relaxed: @escaping (T) -> Bool, _ why: String) -> Binding<T> {
    Binding(get: { value.wrappedValue }, set: { v in
        guard relaxed(v) else { value.wrappedValue = v; return }
        Task { if await Biometrics.confirmOwner(why) { value.wrappedValue = v } }
    })
}

func applyAppearance(_ v: String) {
    NSApp.appearance = v == "light" ? NSAppearance(named: .aqua) : v == "dark" ? NSAppearance(named: .darkAqua) : nil
}

struct SecuritySettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Prefs.timeoutMinutes) private var timeout = 15
    @AppStorage(Prefs.timeoutAction) private var action = "lock"
    @AppStorage(Prefs.lockOnSleep) private var onSleep = true
    @AppStorage(Prefs.lockOnScreenLock) private var onScreenLock = true
    @AppStorage(Prefs.biometricUnlock) private var bio = false
    @AppStorage(Prefs.pinRequireMasterOnRestart) private var pinRestart = false
    @AppStorage(Prefs.lockOnScreensaver) private var onScreensaver = false
    @AppStorage(Prefs.lockOnUserSwitch) private var onUserSwitch = true
    @AppStorage(Prefs.lockOnWindowClose) private var onWindowClose = false
    @AppStorage(Prefs.lockHotkey) private var lockHotkey = "none"
    @AppStorage(Prefs.requireMasterDays) private var masterDays = 0
    @AppStorage(Prefs.autoPromptBiometric) private var autoPrompt = true
    @AppStorage(Prefs.secretAuthMinutes) private var secretAuth = 0
    @AppStorage(Prefs.authBeforeReveal) private var authReveal = true
    @AppStorage(Prefs.authBeforeFill) private var authFill = false
    @AppStorage(Prefs.hideFromCapture) private var hideCapture = false
    @AppStorage(Prefs.rememberEmail) private var rememberEmail = true
    @State private var pinSheet = false
    @State private var pin = ""

    var body: some View {
        Form {
            Section("Vault timeout") {
                Picker("Lock after idle", selection: ownerGuarded($timeout, relaxed: { $0 == 0 || $0 > timeout && timeout != 0 }, "lock the vault less often")) {
                    ForEach([1, 5, 15, 30, 60, 240, 480], id: \.self) { Text($0 < 60 ? "\($0) minute\($0 == 1 ? "" : "s")" : "\($0 / 60) hour\($0 > 60 ? "s" : "")").tag($0) }
                    Text("Never").tag(0)
                }
                Picker("Timeout action", selection: $action) { Text("Lock").tag("lock"); Text("Log out").tag("logout") }
                Toggle("Lock when Mac sleeps", isOn: $onSleep)
                Toggle("Lock when screen locks", isOn: $onScreenLock)
                Toggle("Lock when screen saver starts", isOn: $onScreensaver)
                Toggle("Lock when switching users", isOn: $onUserSwitch)
                Toggle("Lock when the Swiftwarden window closes", isOn: $onWindowClose)
                Picker("Lock shortcut", selection: $lockHotkey) {
                    Text("None").tag("none")
                    Text("⌃⌥⌘L").tag("ctrlOptCmdL")
                    Text("⌃⇧⌘L").tag("ctrlShiftCmdL")
                    Text("⌃⌥⌘\\").tag("ctrlOptCmdBackslash")
                }
                .onChange(of: lockHotkey) { AutofillController.shared.registerLockHotKey() }
                Button("Lock Now") { model.lock() }.disabled(model.phase != .unlocked)
            }
            Section {
                Picker("Ask for Touch ID", selection: ownerGuarded($secretAuth, relaxed: { v in
                    v == 0 || (secretAuth == -1 && v > 0) || (secretAuth > 0 && v > secretAuth)
                }, "ask for Touch ID less often")) {
                    Text("Never").tag(0)
                    Text("Every time").tag(-1)
                    Text("At most every 5 minutes").tag(5)
                    Text("At most every 15 minutes").tag(15)
                }
                if secretAuth != 0 {
                    Toggle("Before showing or copying passwords", isOn: ownerGuarded($authReveal, relaxed: { !$0 }, "stop asking before showing passwords"))
                        .padding(.leading, 16)
                    Toggle("Before autofilling", isOn: ownerGuarded($authFill, relaxed: { !$0 }, "stop asking before autofilling"))
                        .padding(.leading, 16)
                }
                Toggle("Hide Swiftwarden from screenshots and screen sharing", isOn: ownerGuarded($hideCapture, relaxed: { !$0 }, "show Swiftwarden in screenshots"))
                    .onChange(of: hideCapture) { CaptureGuard.applyAll() }
                Toggle("Remember email address", isOn: $rememberEmail)
                    .onChange(of: rememberEmail) { _, on in if !on { Prefs.d.removeObject(forKey: Prefs.lastEmail) } }
            } header: {
                Text("Privacy")
            } footer: {
                Text("Touch ID falls back to your Mac password on Macs without it. Items with master password re-prompt always ask for the master password instead. Hiding from screen capture also keeps screen-reading AI agents from seeing Swiftwarden.")
                    .font(.caption)
            }
            Section("Unlock options") {
                Toggle("Unlock with Touch ID", isOn: Binding(get: { model.biometricEnabled }, set: { on in
                    Task { if !(await model.setBiometric(on)) { bio = false } }
                }))
                .disabled(!Biometrics.available || model.phase != .unlocked)
                Toggle("Unlock with PIN", isOn: Binding(get: { model.pinEnabled }, set: { on in
                    if on { pin = ""; pinSheet = true } else { Task { try? await model.setPIN(nil, requireMasterOnRestart: false) } }
                }))
                .disabled(model.phase != .unlocked)
                if model.pinEnabled {
                    Text(pinRestart ? "Master password required after restart" : "PIN works after restart").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Ask for Touch ID when Swiftwarden opens", isOn: $autoPrompt).disabled(!model.biometricEnabled)
                Picker("Require master password", selection: ownerGuarded($masterDays, relaxed: { v in v == 0 || (masterDays != 0 && v > masterDays) }, "require your master password less often")) {
                    Text("Never").tag(0)
                    Text("Every day").tag(1)
                    Text("Every week").tag(7)
                    Text("Every 2 weeks").tag(14)
                    Text("Every 30 days").tag(30)
                }
                .onChange(of: masterDays) { _, d in
                    if d > 0, Prefs.d.object(forKey: Prefs.lastMasterUnlock) == nil { model.noteMasterPassword() }
                }
                if masterDays > 0 {
                    Text(model.masterPasswordDue ? "Touch ID and PIN are paused until you enter your master password."
                         : "Touch ID and PIN keep working until it's been \(masterDays == 1 ? "a day" : "\(masterDays) days") since you last entered your master password.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let fp = model.service?.fingerprintPhrase() {
                Section("Fingerprint phrase") {
                    Text(fp).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $pinSheet) {
            Form {
                Text("Set a PIN to unlock Swiftwarden. Your PIN settings reset if you log out.").font(.callout)
                SecureField("PIN", text: $pin)
                Toggle("Require master password on app restart", isOn: $pinRestart)
            }
            .formStyle(.grouped)
            .frame(width: 360)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pinSheet = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Set PIN") {
                        let p = pin, r = pinRestart
                        Task { try? await model.setPIN(p, requireMasterOnRestart: r); pinSheet = false }
                    }
                    .disabled(pin.count < 4)
                }
            }
        }
    }
}

struct AutofillSettings: View {
    @AppStorage(Prefs.autofillEnabled) private var enabled = true
    @AppStorage(Prefs.autofillSuggestions) private var suggestions = true
    @AppStorage(Prefs.fillMethod) private var method = "type"
    @AppStorage(Prefs.autoSubmit) private var submit = false
    @AppStorage(Prefs.copyTotpAfterFill) private var copyTotp = true
    @AppStorage(Prefs.hotkey) private var hotkey = "cmdShiftL"
    @AppStorage(Prefs.autofillTargets) private var targets = "all"
    @AppStorage(Prefs.autofillCards) private var cards = true
    @AppStorage(Prefs.autofillIdentities) private var identities = true
    @AppStorage(Prefs.autofillBlockHTTP) private var blockHTTP = false
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: trusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(trusted ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accessibility access")
                        Text(trusted ? "Granted. Swiftwarden can detect fields in other apps." : "Not granted. Autofill in other apps is off.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !trusted {
                        Button("Grant Access…") {
                            AutofillController.shared.requestPermission()
                            openAccessibilityPane()
                        }
                    }
                }
                if !trusted {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Already switched on in System Settings? macOS ties the permission to one build of the app, so updates can leave a stale entry behind.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Reset Permission") { resetPermission() }
                    }
                }
            } footer: {
                Text("Swiftwarden reads which field is focused in other apps to detect login forms. Nothing leaves your Mac.").font(.caption)
            }
            Toggle("Autofill in other apps", isOn: $enabled)
                .onChange(of: enabled) { AutofillController.shared.attach(NSWorkspace.shared.frontmostApplication) }
            Toggle("Suggest logins when a password field is focused", isOn: $suggestions).disabled(!enabled)
            Toggle("Fill cards", isOn: $cards).disabled(!enabled)
            Toggle("Fill identities (names, addresses)", isOn: $identities).disabled(!enabled)
            Toggle("Never fill passwords on unsecured (HTTP) pages", isOn: $blockHTTP).disabled(!enabled || targets == "apps")
            Picker("Quick fill shortcut", selection: $hotkey) {
                Text("⇧⌘L").tag("cmdShiftL")
                Text("⌥⌘L").tag("optCmdL")
                Text("⌃⇧L").tag("ctrlShiftL")
                Text("⇧⌘\\").tag("cmdShiftBackslash")
                Text("None").tag("none")
            }
            .onChange(of: hotkey) { AutofillController.shared.registerHotKey() }
            Picker("Fill method", selection: $method) {
                Text("Type keystrokes").tag("type")
                Text("Set field value").tag("value")
                Text("Paste").tag("paste")
            }
            Toggle("Press Return after filling", isOn: $submit)
            Toggle("Copy verification code after filling", isOn: $copyTotp)
            AutofillScopeSection()
            TrustedBrowsersSection()
        }
        .formStyle(.grouped)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in trusted = AXIsProcessTrusted() }
    }

    private func openAccessibilityPane() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    private func resetPermission() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", "Accessibility", Flavor.bundleId]
        try? p.run()
        p.waitUntilExit()
        AutofillController.shared.requestPermission()
        openAccessibilityPane()
    }
}

struct AutofillScopeSection: View {
    @AppStorage(Prefs.autofillTargets) private var targets = "all"
    @State private var scope = AutofillPolicy.scope
    @State private var denied = AutofillPolicy.denied
    @State private var allowed = AutofillPolicy.allowed

    private var list: Binding<[AppEntry]> { scope == .only ? $allowed : $denied }

    var body: some View {
        Section {
            Picker("Fill in", selection: $targets) {
                Text("Websites and apps").tag("all")
                Text("Only apps").tag("apps")
                Text("Only websites").tag("websites")
            }
            .onChange(of: targets) { AutofillController.shared.attach(NSWorkspace.shared.frontmostApplication) }
            Picker("Apps and browsers", selection: $scope) {
                ForEach(AutofillScope.allCases) { Text($0.title).tag($0) }
            }
            if scope != .all {
                ForEach(list.wrappedValue) { e in
                    AppEntryRow(entry: e) { list.wrappedValue.removeAll { $0.id == e.id } }
                }
                if list.wrappedValue.isEmpty {
                    Text(scope == .only ? "Autofill stays off everywhere until you add an app." : "No apps excluded yet.")
                        .foregroundStyle(.secondary)
                }
                AddAppButton(title: "Add App…", excluding: Set(list.wrappedValue.map(\.id))) { url in
                    guard let e = AutofillPolicy.entry(at: url), e.bundleId != Flavor.bundleId,
                          !list.wrappedValue.contains(where: { $0.id == e.id }) else { return nil }
                    list.wrappedValue.append(e)
                    list.wrappedValue.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    return nil
                }
            }
        } header: {
            Text("Where to Autofill")
        } footer: {
            Text((targets == "apps" ? "Websites are never filled. " : targets == "websites" ? "Only websites in trusted browsers are filled, never native apps. " : "")
                 + (scope == .only ? "Suggestions and the quick fill shortcut only work in the apps and browsers listed here."
                 : scope == .except ? "Swiftwarden never offers to fill in the apps listed here." : "Swiftwarden offers to fill in every app and trusted browser."))
                .font(.caption)
        }
        .onChange(of: scope) { AutofillPolicy.scope = scope }
        .onChange(of: denied) { AutofillPolicy.denied = denied }
        .onChange(of: allowed) { AutofillPolicy.allowed = allowed }
    }
}

struct TrustedBrowsersSection: View {
    @State private var trusted = AutofillPolicy.trustedBrowsers
    @State private var builtIn = AutofillPolicy.builtInInstalled
    @State private var showBuiltIn = false
    @State private var error: String?

    var body: some View {
        Section {
            ForEach(trusted) { e in
                AppEntryRow(entry: e, detail: e.team.map { $0 == "apple" ? "Signed by Apple" : "Team \($0)" }) {
                    trusted.removeAll { $0.id == e.id }
                }
            }
            AddAppButton(title: "Add Browser…", excluding: Set(trusted.map(\.id)).union(builtIn.map(\.id))) { url in
                guard let e = AutofillPolicy.entry(at: url) else { return "That doesn't look like an app." }
                if AutofillPolicy.isBuiltInBrowser(e.bundleId) { return "\(e.name) is already supported." }
                if e.bundleId == Flavor.bundleId || trusted.contains(where: { $0.id == e.id }) { return nil }
                guard e.team != nil else {
                    return "\(e.name) isn't signed by an identified developer, so Swiftwarden can't verify the website addresses it reports."
                }
                trusted.append(e)
                trusted.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                return nil
            }
            DisclosureGroup("Built-in browsers (\(builtIn.count) installed)", isExpanded: $showBuiltIn) {
                ForEach(builtIn) { AppEntryRow(entry: $0) }
            }
        } header: {
            Text("Trusted Browsers")
        } footer: {
            Text("Swiftwarden matches logins by website only in browsers it trusts. Each browser you add is pinned to its developer's signature; if that changes, Swiftwarden stops filling there.")
                .font(.caption)
        }
        .onChange(of: trusted) { AutofillPolicy.trustedBrowsers = trusted }
        .alert("Can't Add Browser", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
        .environment(\.addAppError, { error = $0 })
    }
}

private struct AddAppErrorKey: EnvironmentKey {
    static let defaultValue: (String) -> Void = { _ in }
}

extension EnvironmentValues {
    var addAppError: (String) -> Void {
        get { self[AddAppErrorKey.self] }
        set { self[AddAppErrorKey.self] = newValue }
    }
}

struct AppEntryRow: View {
    let entry: AppEntry
    var detail: String?
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: entry.icon).resizable().frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name)
                Text(detail ?? entry.bundleId).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let onRemove {
                Button(action: onRemove) { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .help("Remove")
            }
        }
    }
}

struct AddAppButton: View {
    let title: String
    let excluding: Set<String>
    let onPick: (URL) -> String?
    @Environment(\.addAppError) private var report
    @State private var running = AutofillPolicy.runningApps

    var body: some View {
        Menu(title) {
            let apps = running.filter { !excluding.contains($0.id) && $0.path != nil }
            if !apps.isEmpty {
                Section("Open Apps") {
                    ForEach(apps) { e in
                        Button {
                            pick(URL(fileURLWithPath: e.path!))
                        } label: {
                            Label { Text(e.name) } icon: { Image(nsImage: small(e.icon)) }
                        }
                    }
                }
            }
            Button("Choose App…") { choose() }
        }
        .fixedSize()
        .onAppear { running = AutofillPolicy.runningApps }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in running = AutofillPolicy.runningApps }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in running = AutofillPolicy.runningApps }
    }

    private func small(_ i: NSImage) -> NSImage {
        let c = i.copy() as! NSImage
        c.size = NSSize(width: 16, height: 16)
        return c
    }

    private func pick(_ url: URL) {
        if let msg = onPick(url) { report(msg) }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(pick)
    }
}

struct AccountSettings: View {
    @Environment(AppModel.self) private var model
    @State private var exportFormat = "json"
    @State private var exporting = false
    @State private var exportPassword = ""
    @State private var filePassword = ""
    @State private var importing = false
    @State private var importNeedsPassword: Data?
    @State private var importPassword = ""
    @State private var status: String?

    var body: some View {
        Form {
            if let a = model.account {
                Section("Account") {
                    LabeledContent("Email", value: a.email)
                    LabeledContent("Server", value: a.env.label)
                    if let d = a.lastSync { LabeledContent("Last sync", value: d.formatted()) }
                    HStack {
                        Button("Sync Now") { Task { await model.sync() } }.disabled(model.phase != .unlocked || model.syncing)
                        Spacer()
                        Button("Web Vault…") { NSWorkspace.shared.open(URL(string: a.env.webVaultURL)!) }
                        Button("Log Out", role: .destructive) { model.logout() }
                    }
                }
                Section {
                    Picker("Format", selection: $exportFormat) {
                        Text(".json").tag("json"); Text(".csv").tag("csv"); Text(".json (password protected)").tag("encrypted")
                    }
                    if exportFormat == "encrypted" { SecureField("File password", text: $filePassword) }
                    Button("Export Vault…") { exportPassword = ""; exporting = true }
                        .disabled(model.phase != .unlocked || (exportFormat == "encrypted" && filePassword.count < 8))
                } header: { Text("Export") } footer: {
                    Text("Unencrypted exports contain your passwords in plain text.").font(.caption)
                }
                Section("Import") {
                    Button("Import from File…") { importing = true }.disabled(model.phase != .unlocked)
                    Text("Bitwarden (.json, .csv, password-protected .json), Chrome, Edge, Firefox, Safari, 1Password and other CSV exports.").font(.caption).foregroundStyle(.secondary)
                    if let status { Text(status).font(.caption) }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $exporting) { exportSheet }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .commaSeparatedText, .plainText, .data]) { r in
            guard let u = try? r.get() else { return }
            let ok = u.startAccessingSecurityScopedResource()
            defer { if ok { u.stopAccessingSecurityScopedResource() } }
            guard let d = try? Data(contentsOf: u) else { return }
            if Importer.needsPassword(d) { importPassword = ""; importNeedsPassword = d } else { runImport(d, nil) }
        }
        .alert("File password", isPresented: Binding(get: { importNeedsPassword != nil }, set: { if !$0 { importNeedsPassword = nil } })) {
            SecureField("Password", text: $importPassword)
            Button("Import") { if let d = importNeedsPassword { runImport(d, importPassword) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    var exportSheet: some View {
        VStack(spacing: 12) {
            Text("Confirm vault export").font(.headline)
            SecureField("Master password", text: $exportPassword).textFieldStyle(.roundedBorder)
            HStack {
                Button("Cancel") { exporting = false }
                Spacer()
                Button("Export") {
                    Task {
                        guard await model.verifyMasterPassword(exportPassword) else { status = "Invalid master password"; exporting = false; return }
                        exporting = false
                        doExport()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 320)
    }

    func doExport() {
        let personal = model.ciphers.filter { $0.organizationId == nil }
        let stamp = Date().formatted(.iso8601.year().month().day())
        do {
            let data: Data
            var name = "bitwarden_export_\(stamp)"
            switch exportFormat {
            case "csv": data = Data(Exporter.csv(ciphers: personal, folders: model.folders).utf8); name += ".csv"
            case "encrypted": data = try Exporter.encryptedJSON(ciphers: personal, folders: model.folders, password: filePassword); name += "_encrypted.json"
            default: data = try Exporter.json(ciphers: personal, folders: model.folders); name += ".json"
            }
            revealInFinderSave(data, name: name)
        } catch { status = error.localizedDescription }
    }

    func runImport(_ d: Data, _ pw: String?) {
        Task {
            do {
                let r = try Importer.detect(d, password: pw)
                try await model.service?.importVault(ciphers: r.ciphers, folders: r.folders, relations: r.relations)
                status = "Imported \(r.ciphers.count) items."
                await model.sync()
            } catch { status = "Import failed: \(error.localizedDescription)" }
        }
    }
}
