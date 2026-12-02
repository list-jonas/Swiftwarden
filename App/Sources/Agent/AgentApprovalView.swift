import AppKit
import SwiftUI
import SwiftwardenCore

/// Shows agent requests one at a time. Releasing a secret needs Touch ID or the Mac's password, so an agent that can
/// click on screen still can't approve its own request. Unanswered requests are denied after two minutes.
@MainActor
final class AgentApprovals {
    static let shared = AgentApprovals()
    static let timeout: Duration = .seconds(120)
    static let maxQueued = 6

    private let panel = FloatingPanel(canKey: true, level: .modalPanel)
    private let noticePanel = FloatingPanel(canKey: false)
    private var noticeTask: Task<Void, Never>?

    /// A passing note for things that happened without asking, so they never happen silently.
    func notice(_ who: Requester, _ text: String) {
        let view = HStack(spacing: 10) {
            Image(nsImage: who.icon).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(who.title).font(.system(size: 12, weight: .semibold))
                Text(text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "lock.shield").foregroundStyle(.tint)
        }
        .padding(10)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.1)))
        let vis = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        noticePanel.show(view, near: CGRect(x: vis.maxX - 330, y: vis.maxY - 4, width: 1, height: 1))
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { AgentApprovals.shared.noticePanel.hide() }
        }
    }
    private var queue: [(request: ApprovalRequest, done: CheckedContinuation<ApprovalDecision, Never>)] = []
    private var current: UUID?
    private var timer: Task<Void, Never>?

    func ask(_ r: ApprovalRequest) async -> ApprovalDecision {
        guard queue.count < Self.maxQueued else { return .deny }
        return await withCheckedContinuation { cont in
            queue.append((r, cont))
            showNext()
        }
    }

    /// The agent went away: drop its requests, including one that is on screen.
    func cancel(connection: UUID) {
        for r in queue.map(\.request) where r.connection == connection {
            if r.id == current { finish(r.id, .deny) } else if let i = queue.firstIndex(where: { $0.request.id == r.id }) {
                queue.remove(at: i).done.resume(returning: .deny)
            }
        }
    }

    private func showNext() {
        guard current == nil, let r = queue.first?.request else { return }
        current = r.id
        let view = AgentApprovalView(request: r) { AgentApprovals.shared.finish(r.id, $0) }.environment(AppModel.shared)
        NSApp.activate(ignoringOtherApps: true)
        panel.showCentered(view)
        timer = Task {
            try? await Task.sleep(for: Self.timeout)
            if !Task.isCancelled { AgentApprovals.shared.finish(r.id, .deny) }
        }
    }

    func finish(_ id: UUID, _ d: ApprovalDecision) {
        guard current == id, let i = queue.firstIndex(where: { $0.request.id == id }) else { return }
        let done = queue.remove(at: i).done
        current = nil
        timer?.cancel()
        panel.hide()
        done.resume(returning: d)
        showNext()
    }
}

struct AgentApprovalView: View {
    @Environment(AppModel.self) private var model
    let request: ApprovalRequest
    let onDecide: (ApprovalDecision) -> Void

    @State private var selected: Set<String> = []
    @State private var added: [Cipher] = []
    @State private var query = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @State private var preselected = false
    @AppStorage(Prefs.agentSessionHours) private var hours = 8

    private var broker: AgentBroker { .shared }
    private var who: String { request.requester.title }
    private var hoursText: String { "\(hours) hour\(hours == 1 ? "" : "s")" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let p = request.purpose { purpose(p) }
            if model.phase != .unlocked {
                locked
            } else {
                switch request.kind {
                case let .logins(website, q): logins(website: website, query: q)
                case let .reveal(website, q, id): logins(website: website, query: q, itemId: id, reveal: true)
                case let .run(plan): run(plan)
                case let .save(c, generated): save(c, generated: generated)
                case .unlock: EmptyView()
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            buttons
        }
        .padding(18)
        .frame(width: 460)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.12)))
        .onAppear(perform: preselect)
        .onChange(of: model.phase) { preselect() }
    }

    // MARK: Parts

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: request.requester.icon).resizable().frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                Text(request.requester.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(request.requester.chain.map { "\($0.pid)  \($0.path)" }.joined(separator: "\n"))
            }
            Spacer(minLength: 0)
            Image(systemName: "lock.shield").font(.title2).foregroundStyle(.tint)
        }
    }

    private var title: String {
        switch request.kind {
        case let .logins(website, query):
            if let h = website.flatMap(URLMatcher.host(of:)) { return "\(who) wants to sign in to \(h)" }
            return query.map { "\(who) wants to sign in with “\($0)”" } ?? "\(who) wants to sign in to a website"
        case let .reveal(website, query, _):
            if let h = website.flatMap(URLMatcher.host(of:)) { return "\(who) wants the password for \(h)" }
            return query.map { "\(who) wants the password for “\($0)”" } ?? "\(who) wants a password"
        case .run: return "\(who) wants to run a command with secrets"
        case .save: return "\(who) wants to save a new item"
        case .unlock: return "\(who) is waiting for you to unlock Swiftwarden"
        }
    }

    private func purpose(_ p: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("“\(p)”").font(.callout).italic().fixedSize(horizontal: false, vertical: true)
            Text("Written by the agent. Swiftwarden can't check it.").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    private var locked: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Swiftwarden is locked. Unlock to see what's requested.", systemImage: "lock.fill").font(.callout)
            if model.touchIDUnlockAvailable {
                Button { unlockBio() } label: { Label("Unlock with Touch ID", systemImage: "touchid") }.disabled(busy)
            }
            HStack {
                SecureField("Master password", text: $password).textFieldStyle(.roundedBorder).onSubmit(unlockPassword)
                Button("Unlock", action: unlockPassword).disabled(password.isEmpty || busy)
            }
        }
    }

    private func logins(website: String?, query q: String?, itemId: String? = nil, reveal: Bool = false) -> some View {
        let candidates = reveal ? broker.revealCandidates(website: website, query: q, itemId: itemId) : broker.loginCandidates(website: website, query: q)
        let shown = candidates + added.filter { a in !candidates.contains { $0.id == a.id } }
        let results = query.isEmpty ? [] : broker.searchLogins(query).filter { r in !shown.contains { $0.id == r.id } }
        return VStack(alignment: .leading, spacing: 8) {
            if shown.isEmpty {
                Text(website.flatMap(URLMatcher.host(of:)).map { "No saved login that agents may use matches \($0)." } ?? "No matching login.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(shown) { c in loginRow(c) }
            TextField("Add another login…", text: $query).textFieldStyle(.roundedBorder)
            ForEach(results.prefix(5)) { c in
                Button {
                    added.append(c)
                    selected.insert(c.id)
                    query = ""
                } label: {
                    HStack(spacing: 8) {
                        ItemIcon(cipher: c, size: 20)
                        Text(c.displayName).lineLimit(1)
                        Text(c.login?.username ?? "").foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Image(systemName: "plus.circle")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if reveal {
                Label("\(who) gets the username, password and current verification code of the logins you approve, and can use them anywhere. It may get them again without asking until this agent session ends, the vault locks, or after \(hoursText).", systemImage: "eye")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("\(who) sees only the title, username and websites of the logins you approve. Swiftwarden fills the password and verification codes into the matching site itself. Access ends with this agent session, when the vault locks, or after \(hoursText).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(busy)
    }

    private func loginRow(_ c: Cipher) -> some View {
        Toggle(isOn: Binding(get: { selected.contains(c.id) }, set: { on in if on { selected.insert(c.id) } else { selected.remove(c.id) } })) {
            HStack(spacing: 10) {
                ItemIcon(cipher: c, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.displayName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text([c.login?.username, c.primaryHost].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if c.hasTotp { Image(systemName: "clock").foregroundStyle(.secondary).help("Has a verification code") }
            }
        }
        .toggleStyle(.checkbox)
    }

    private func run(_ plan: RunPlan) -> some View {
        let res = broker.resolveRefs(plan.refs)
        let risky = plan.env.keys.filter(AgentRequest.isRiskyEnv).sorted()
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                ScrollView {
                    Text("$ " + AgentBroker.commandLine(plan.command))
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 96)
                .fixedSize(horizontal: false, vertical: true)
                if let p = plan.program, p != plan.command.first {
                    Text("runs " + (p as NSString).abbreviatingWithTildeInPath).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if let cwd = plan.cwd { Text("in " + (cwd as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
            .padding(10)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            ForEach(res) { r in
                HStack(spacing: 8) {
                    Text(r.name).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                    Image(systemName: "arrow.left").font(.caption).foregroundStyle(.secondary)
                    if let c = r.item {
                        ItemIcon(cipher: c, size: 18)
                        Text(c.displayName).lineLimit(1)
                        Text(AgentBroker.fieldLabel(r.field)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let p = r.problem {
                        Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
            }
            let shownEnv = plan.env.keys.sorted()
            if !shownEnv.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(shownEnv, id: \.self) { k in
                        Text("\(k)=\(plan.env[k]!)").font(.caption.monospaced()).lineLimit(1).truncationMode(.tail)
                            .foregroundStyle(risky.contains(k) ? .orange : .secondary)
                    }
                    if !risky.isEmpty {
                        Label("\(risky.joined(separator: ", ")) can make the program run other code.", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            Text("The command receives these values as environment variables, and sw hides them in its output. The command itself can still read them and send them anywhere, so allow only commands you trust.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func save(_ c: Cipher, generated: Bool) -> some View {
        let same = model.ciphers.filter { !$0.isDeleted && $0.displayName.caseInsensitiveCompare(c.displayName) == .orderedSame }
        let folder = broker.folderScope.flatMap { f in model.folders.first { $0.id == f }?.name }
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    ItemIcon(cipher: c, size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.displayName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(c.type == .login ? "Login" : "Secure note").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let u = c.login?.username { row("Username", u) }
                if c.login?.password != nil { row("Password", generated ? "generated by Swiftwarden" : "•••••••• from the agent") }
                if let w = c.login?.uris?.first?.uri { row("Website", URLMatcher.host(of: w) ?? w) }
                if c.hasTotp { row("Verification code", "•••••• from the agent") }
                ForEach(c.fields ?? []) { f in row(f.name ?? "Field", "•••••••• from the agent") }
                row("Folder", folder ?? "No folder")
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            if !same.isEmpty {
                Label("You already have an item named “\(c.displayName)”. This adds another one.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Agents can only add items, never change or delete existing ones. \(who) may use this item until the session ends\(c.type == .login && c.login?.uris?.isEmpty == false ? ", including signing in with it" : "").")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
            Text(value).font(.caption).lineLimit(1).truncationMode(.middle)
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack {
            if case .save = request.kind {
                Button("Don't Save", role: .cancel) { onDecide(.deny) }.keyboardShortcut(.cancelAction)
            } else if case .unlock = request.kind {
                Button("Cancel", role: .cancel) { onDecide(.deny) }.keyboardShortcut(.cancelAction)
            } else {
                Button("Deny", role: .cancel) { onDecide(.deny) }.keyboardShortcut(.cancelAction)
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            switch request.kind {
            case .unlock:
                EmptyView()
            case .logins, .reveal:
                Button { confirm(.session(selected)) } label: { Label("Approve", systemImage: touchID ? "touchid" : "checkmark") }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || model.phase != .unlocked || selected.isEmpty)
            case let .run(plan):
                let res = model.phase == .unlocked ? broker.resolveRefs(plan.refs) : []
                let ok = !res.isEmpty && res.allSatisfy { $0.problem == nil }
                let grants = Set(res.compactMap(\.grant))
                Button("Allow for Session") { confirm(.session(grants)) }
                    .disabled(busy || !ok)
                    .help("Other commands from this \(who) session may get these same values without asking, for up to \(hoursText).")
                Button { confirm(.once(grants)) } label: { Label("Allow Once", systemImage: touchID ? "touchid" : "checkmark") }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || !ok)
            case .save:
                Button("Save") { onDecide(.once([])) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || model.phase != .unlocked)
            }
        }
    }

    // MARK: Actions

    private var touchID: Bool { Prefs.d.bool(forKey: Prefs.agentRequireTouchID) }

    private func preselect() {
        if case .unlock = request.kind, model.phase == .unlocked {
            DispatchQueue.main.async { onDecide(.once([])) }
            return
        }
        guard !preselected, model.phase == .unlocked else { return }
        let first: Cipher?
        switch request.kind {
        case let .logins(website, q): first = broker.loginCandidates(website: website, query: q).first
        case let .reveal(website, q, id): first = broker.revealCandidates(website: website, query: q, itemId: id).first
        default: return
        }
        preselected = true
        if let first { selected = [first.id] }
    }

    private func unlockBio() {
        busy = true
        Task {
            _ = await model.unlockWithBiometrics()
            busy = false
        }
    }

    private func unlockPassword() {
        guard !password.isEmpty else { return }
        busy = true
        let pw = password
        Task {
            do {
                try await model.unlock(password: pw)
                error = nil
            } catch {
                self.error = "Wrong master password."
            }
            password = ""
            busy = false
        }
    }

    /// The system prompt names exactly what is being released, so a changed selection can't hide behind it.
    private func reason(_ d: ApprovalDecision) -> String {
        func clip(_ s: String, _ n: Int) -> String { s.count > n ? s.prefix(n - 1) + "…" : s }
        switch request.kind {
        case .logins:
            let names = selected.compactMap { model.cipher($0)?.displayName }.sorted()
            return clip("let \(who) sign in with \(names.joined(separator: ", "))", 160)
        case .reveal:
            let names = selected.compactMap { model.cipher($0)?.displayName }.sorted()
            return clip("give \(who) the password for \(names.joined(separator: ", "))", 160)
        case let .run(plan):
            let scope = if case .session = d { "this session" } else { "once" }
            let items = broker.resolveRefs(plan.refs).compactMap { $0.item?.displayName }
            return clip("give \(Set(items).sorted().joined(separator: ", ")) to “\(AgentBroker.commandLine(plan.command))” (\(scope))", 180)
        case .save, .unlock:
            return "save the item"
        }
    }

    private func confirm(_ d: ApprovalDecision) {
        busy = true
        error = nil
        let why = reason(d)
        Task {
            let ok = touchID ? await Biometrics.confirmOwner(why) : true
            busy = false
            if ok { onDecide(d) } else { error = "Not approved: authentication was canceled or failed." }
        }
    }
}
