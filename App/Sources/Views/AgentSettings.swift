import SwiftUI
import SwiftwardenCore

struct AgentSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Prefs.agentAccess) private var enabled = false
    @AppStorage(Prefs.agentFolder) private var folder = ""
    @AppStorage(Prefs.agentSessionHours) private var hours = 8
    @AppStorage(Prefs.agentAutoFolder) private var autoFolder = ""
    @AppStorage(Prefs.agentAutoSignIn) private var autoSignIn = true
    @AppStorage(Prefs.agentAutoRun) private var autoRun = false
    @AppStorage(Prefs.agentAskBeforeSave) private var askSave = true
    @AppStorage(Prefs.agentShareSessions) private var share = false
    @AppStorage(Prefs.agentKeepOnLock) private var keepOnLock = false
    @AppStorage(Prefs.agentRequireTouchID) private var touchID = true
    @AppStorage(Prefs.agentAllowReveal) private var allowReveal = true
    @State private var trusted = AXIsProcessTrusted()

    private var broker: AgentBroker { .shared }
    private var helper: String { AgentServer.helperURL.path }

    var body: some View {
        Form {
            Section {
                Toggle("Let AI agents request logins and secrets", isOn: $enabled)
                if enabled, !trusted {
                    Label("Signing in to websites needs Accessibility access (Settings → Autofill).", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
            } footer: {
                Text("Agents ask and you approve each request with Touch ID. An agent can get an approved login itself (get_login, sw get), pass it to a command without seeing it (sw run), or have Swiftwarden fill it into your browser so it never sees the password (sign_in). Agents can also save keys and accounts they create, after you confirm; they can never change or delete existing items.")
                    .font(.caption)
            }
            Section {
                Picker("Items agents can request", selection: $folder) {
                    Text("All items").tag("")
                    ForEach(model.folders) { Text($0.name ?? "Folder").tag($0.id) }
                }
                Toggle("Agents can get passwords they're approved for", isOn: ownerGuarded($allowReveal, relaxed: { $0 }, "let agents get passwords"))
                Picker("Approvals last up to", selection: $hours) {
                    ForEach([1, 4, 8, 24], id: \.self) { Text("\($0) hour\($0 == 1 ? "" : "s")").tag($0) }
                    Text("3 days").tag(72)
                    Text("7 days").tag(168)
                }
            } header: {
                Text("Access")
            } footer: {
                Text("Items protected by master password re-prompt are never offered to agents. Approvals also end when the agent quits\(keepOnLock ? "" : " or the vault locks").")
                    .font(.caption)
            }
            Section {
                Picker("Use without asking", selection: ownerGuarded($autoFolder, relaxed: { !$0.isEmpty }, "let agents use a folder without asking")) {
                    Text("Nothing").tag("")
                    ForEach(model.folders) { Text($0.name ?? "Folder").tag($0.id) }
                }
                if !autoFolder.isEmpty {
                    Toggle("To sign in to websites", isOn: ownerGuarded($autoSignIn, relaxed: { $0 }, "let agents sign in without asking"))
                        .padding(.leading, 16)
                    Toggle("In commands and get_login", isOn: ownerGuarded($autoRun, relaxed: { $0 }, "let commands get secrets without asking"))
                        .padding(.leading, 16)
                }
                Toggle("Ask before agents save new items", isOn: ownerGuarded($askSave, relaxed: { !$0 }, "let agents save items without asking"))
                Toggle("Share approvals between sessions of the same agent", isOn: ownerGuarded($share, relaxed: { $0 }, "share agent approvals between sessions"))
                Toggle("Keep approvals when the vault locks", isOn: ownerGuarded($keepOnLock, relaxed: { $0 }, "keep agent approvals when the vault locks"))
                Toggle("Confirm approvals with Touch ID", isOn: ownerGuarded($touchID, relaxed: { !$0 }, "approve agent requests without Touch ID"))
                ForEach(warnings, id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                }
            } header: {
                Text("Fewer Approvals")
            } footer: {
                Text("Anything that happens without asking shows a short notice and appears in Recent Activity. Making these settings less strict needs Touch ID.")
                    .font(.caption)
            }
            Section {
                SetupRow(title: "Claude Code", command: "claude mcp add swiftwarden -- \(Self.quote(helper)) mcp")
                SetupRow(title: "Codex", command: "codex mcp add swiftwarden -- \(Self.quote(helper)) mcp")
                SetupRow(title: "Other MCP clients", command: #"{"mcpServers": {"swiftwarden": {"command": "\#(helper)", "args": ["mcp"]}}}"#)
                SetupRow(title: "sw command", command: "sudo ln -sf \(Self.quote(helper)) /usr/local/bin/sw")
            } header: {
                Text("Connect an Agent")
            } footer: {
                Text("Homebrew installs the sw command for you. `sw run --env TOKEN=sw://GitHub/token -- gh …` runs a command with a secret in its environment after you approve it, and `… | sw save --title Name` saves a secret a command printed.")
                    .font(.caption)
            }
            Section("Active Sessions") {
                if broker.sessions.isEmpty {
                    Text("No agent has access right now.").foregroundStyle(.secondary)
                }
                ForEach(broker.sessions) { s in
                    HStack(spacing: 10) {
                        Image(nsImage: s.requester.icon).resizable().frame(width: 22, height: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.requester.title)
                            Text(sessionDetail(s)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Button("Revoke") { broker.revoke(s.id) }
                    }
                }
                if broker.sessions.count > 1 {
                    Button("Revoke All", role: .destructive) { broker.revokeAll() }
                }
            }
            Section {
                if model.phase != .unlocked {
                    Text("Unlock to see recent activity.").foregroundStyle(.secondary)
                } else if broker.activity.isEmpty {
                    Text("No agent requests yet.").foregroundStyle(.secondary)
                }
                ForEach(broker.activity.prefix(40)) { e in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack {
                            Text("\(e.agent) · \(e.action)").font(.callout)
                            Spacer()
                            Text(e.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(e.detail).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                        Text(e.outcome).font(.caption).foregroundStyle(e.outcome.hasPrefix("Denied") || e.outcome.hasPrefix("Failed") ? .orange : .secondary)
                    }
                }
            } header: {
                HStack {
                    Text("Recent Activity")
                    Spacer()
                    if !broker.activity.isEmpty { Button("Clear") { broker.clearActivity() }.controlSize(.small) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { broker.loadActivity() }
        .onChange(of: model.phase) { broker.loadActivity() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in trusted = AXIsProcessTrusted() }
    }

    private var warnings: [String] {
        var out: [String] = []
        if !autoFolder.isEmpty, !folder.isEmpty, autoFolder != folder {
            out.append("Agents are limited to another folder, so nothing in this one is used.")
        }
        if !autoFolder.isEmpty, autoRun {
            out.append("Commands get secrets from this folder without asking, and a command can send them anywhere. Keep only low-risk keys there.")
        }
        if !touchID { out.append("Without Touch ID, an agent that can control your screen could click Approve itself.") }
        if share { out.append("Any program started by the same agent app can use what you approved for it.") }
        return out
    }

    private func sessionDetail(_ s: AgentSession) -> String {
        var parts: [String] = []
        if !s.logins.isEmpty { parts.append("\(s.logins.count) login\(s.logins.count == 1 ? "" : "s")") }
        if !s.secrets.isEmpty { parts.append("\(s.secrets.count) secret\(s.secrets.count == 1 ? "" : "s")") }
        if !s.revealed.isEmpty { parts.append("\(s.revealed.count) password\(s.revealed.count == 1 ? "" : "s")") }
        parts.append("until \(s.expires.formatted(date: .omitted, time: .shortened))")
        return parts.joined(separator: " · ")
    }

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

private struct SetupRow: View {
    @Environment(AppModel.self) private var model
    let title: String
    let command: String

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(command).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            Spacer()
            Button("Copy") { model.copy(command, "command", sensitive: false) }
        }
    }
}
