import AppKit
import SwiftwardenCore

/// What one agent may use without asking again. Grants end with the session, after the session length,
/// or when the vault locks, whichever comes first.
struct AgentSession: Identifiable {
    enum Key: Hashable {
        case connection(UUID)
        case process(pid_t, Double)
        /// Shared by every session of one agent, when the user allows that.
        case agent(String)
    }

    let id = UUID()
    let key: Key
    let requester: Requester
    let started: Date
    var expires: Date
    /// Item ids `sign_in` may fill.
    var logins: Set<String> = []
    /// `itemId/field` pairs `sw run` may hand out.
    var secrets: Set<String> = []
    /// Item ids `get_login` / `sw get` may hand to the agent itself.
    var revealed: Set<String> = []
    var lastUsed: Date
}

struct AgentLogEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var date: Date
    var agent: String
    var action: String
    var detail: String
    var outcome: String
}

struct ResolvedRef: Identifiable, Hashable {
    let name: String
    let ref: String
    let item: Cipher?
    let field: String
    let problem: String?
    var id: String { name }
    var grant: String? { item.map { AgentBroker.grantKey($0.id, field) } }
}

struct RunPlan {
    let command: [String]
    let program: String?
    let cwd: String?
    let env: [String: String]
    let refs: [String: String]
}

struct ApprovalRequest: Identifiable {
    enum Kind {
        case logins(website: String?, query: String?)
        /// The agent itself gets the username, password and code (`get_login`, `sw get`, `sw run --domain`).
        case reveal(website: String?, query: String?, itemId: String?)
        case run(RunPlan)
        case save(Cipher, generated: Bool)
        /// Something the user already allowed is waiting for the vault to unlock.
        case unlock
    }

    let id = UUID()
    let kind: Kind
    let requester: Requester
    let purpose: String?
    var connection: UUID?
}

enum ApprovalDecision: Equatable {
    case deny
    case once(Set<String>)
    case session(Set<String>)
}

@MainActor @Observable
final class AgentBroker {
    static let shared = AgentBroker()

    var sessions: [AgentSession] = []
    var activity: [AgentLogEntry] = []
    @ObservationIgnored var approve: (ApprovalRequest) async -> ApprovalDecision = { await AgentApprovals.shared.ask($0) }
    @ObservationIgnored var performSignIn: (Cipher, String?) async -> Result<String, AgentError> = { await AgentSignIn.run($0, website: $1) }
    @ObservationIgnored var saveItem: (Cipher) async throws -> Cipher = { try await AppModel.shared.save($0) }
    @ObservationIgnored var isAlive: (ProcessNode) -> Bool = ProcessTree.isAlive
    @ObservationIgnored private var liveConnections: Set<UUID> = []
    @ObservationIgnored private var activityLoaded = false
    @ObservationIgnored private var pruneTimer: Timer?

    private var model: AppModel { .shared }

    var enabled: Bool { Prefs.d.bool(forKey: Prefs.agentAccess) }
    var folderScope: String? { (Prefs.d.string(forKey: Prefs.agentFolder)).flatMap { $0.isEmpty ? nil : $0 } }
    var sessionLength: TimeInterval { Double(max(1, Prefs.d.integer(forKey: Prefs.agentSessionHours))) * 3600 }
    var autoFolder: String? { (Prefs.d.string(forKey: Prefs.agentAutoFolder)).flatMap { $0.isEmpty ? nil : $0 } }
    var autoSignIn: Bool { autoFolder != nil && Prefs.d.bool(forKey: Prefs.agentAutoSignIn) }
    var autoRun: Bool { autoFolder != nil && Prefs.d.bool(forKey: Prefs.agentAutoRun) }
    var askBeforeSave: Bool { Prefs.d.bool(forKey: Prefs.agentAskBeforeSave) }
    var shareSessions: Bool { Prefs.d.bool(forKey: Prefs.agentShareSessions) }
    var keepOnLock: Bool { Prefs.d.bool(forKey: Prefs.agentKeepOnLock) }
    var allowReveal: Bool { Prefs.d.bool(forKey: Prefs.agentAllowReveal) }
    @ObservationIgnored var notify: (Requester, String) -> Void = { AgentApprovals.shared.notice($0, $1) }

    /// Items the user lets agents use without asking.
    func isAutoApproved(_ c: Cipher) -> Bool { autoFolder.map { c.folderId == $0 } ?? false }

    var status: AgentStatus {
        AgentStatus(enabled: enabled, locked: model.phase != .unlocked, loggedIn: model.phase != .loggedOut, sessions: sessions.count)
    }

    func startMaintenance() {
        guard pruneTimer == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in MainActor.assumeIsolated { AgentBroker.shared.prune() } }
        t.tolerance = 10
        pruneTimer = t
    }

    // MARK: Requests

    func handle(_ r: AgentRequest, from who: Requester, connection: UUID) async -> AgentResponse {
        prune()
        liveConnections.insert(connection)
        let key = loginKey(who, connection)
        if r.op == .status { return AgentResponse(status: status) }
        guard enabled else {
            return .failure("disabled", "Agent access is turned off. Ask the user to turn it on in Swiftwarden → Settings → Agents.")
        }
        guard model.phase != .loggedOut else { return .failure("loggedOut", "Swiftwarden is not logged in.") }
        switch r.op {
        case .status: return AgentResponse(status: status)
        case .requestLogins: return await requestLogins(r, who, connection)
        case .signIn: return await signIn(r, who, key, connection)
        case .listApproved: return AgentResponse(items: approvedItems(key))
        case .endSession:
            end(key)
            if let k = secretKey(who) { end(k) }
            return AgentResponse(message: "Access ended. Call request_logins again if you need a login later.")
        case .resolve: return await resolve(r, who, connection)
        case .save: return await save(r, who, connection)
        case .getLogin: return await getLogin(r, who, connection)
        }
    }

    private func requestLogins(_ r: AgentRequest, _ who: Requester, _ connection: UUID) async -> AgentResponse {
        let website = r.website.flatMap(AutofillController.normalizedURL)
        let query = Self.clean(r.query, max: 100)
        let place = website.flatMap(URLMatcher.host(of:)) ?? query ?? "a website"
        if autoSignIn, await ensureUnlocked(who, connection) {
            let auto = Set(loginCandidates(website: website, query: query).filter(isAutoApproved).map(\.id))
            if !auto.isEmpty {
                var s = session(loginKey(who, connection), who)
                s.logins.formUnion(auto)
                store(s)
                record(who, "Login request", place, "Approved automatically: " + names(auto))
                notify(who, "can sign in to \(place) with \(names(auto))")
                return AgentResponse(message: "These logins are approved. Call sign_in with an item id while the sign-in page is the active browser tab.",
                                     items: overview(auto))
            }
        }
        let decision = await approve(ApprovalRequest(kind: .logins(website: website, query: query), requester: who,
                                                     purpose: Self.clean(r.purpose, max: 300), connection: connection))
        let ids: Set<String>
        switch decision {
        case .deny:
            record(who, "Login request", place, "Denied")
            return .failure("denied", "The user denied access. Don't ask again unless the user tells you to.")
        case let .once(s), let .session(s): ids = s
        }
        let usable = ids.filter { model.cipher($0).map { usableForSignIn($0) } ?? false }
        guard !usable.isEmpty else { return .failure("denied", "The user approved no logins.") }
        let key = loginKey(who, connection)
        if case .connection = key, !liveConnections.contains(connection) {
            return .failure("closed", "The connection closed before the user answered.")
        }
        var s = session(key, who)
        s.logins.formUnion(usable)
        store(s)
        record(who, "Login request", place, "Approved " + names(usable))
        return AgentResponse(message: "The user approved these logins. Call sign_in with an item id while the sign-in page is the active browser tab.",
                             items: overview(usable))
    }

    private func signIn(_ r: AgentRequest, _ who: Requester, _ key: AgentSession.Key, _ connection: UUID) async -> AgentResponse {
        guard let id = r.itemId, !id.isEmpty else { return .failure("badRequest", "item_id is required.") }
        let granted = sessions.first(where: { $0.key == key })?.logins.contains(id) ?? false
        if granted || autoSignIn, !(await ensureUnlocked(who, connection)) { return .failure("locked", "Swiftwarden is locked.") }
        guard model.phase == .unlocked else {
            return .failure("notApproved", "That login isn't approved for this session. Call request_logins first.")
        }
        let c = model.cipher(id)
        guard granted || (c.map { autoSignIn && isAutoApproved($0) } ?? false) else {
            return .failure("notApproved", "That login isn't approved for this session. Call request_logins first.")
        }
        guard let c, usableForSignIn(c) else {
            return .failure("notFound", "That login is no longer available to agents.")
        }
        touch(key)
        let result = await performSignIn(c, r.website)
        switch result {
        case let .success(msg):
            record(who, "Sign in", c.displayName, "Filled")
            return AgentResponse(message: msg)
        case let .failure(e):
            record(who, "Sign in", c.displayName, "Failed: \(e.message)")
            return AgentResponse(error: e)
        }
    }

    private func resolve(_ r: AgentRequest, _ who: Requester, _ connection: UUID) async -> AgentResponse {
        guard let refs = r.refs, !refs.isEmpty else { return .failure("badRequest", "No sw:// references to resolve.") }
        guard let command = r.command, !command.isEmpty else { return .failure("badRequest", "No command given.") }
        let key = secretKey(who)
        let summary = Self.commandLine(command)
        let existing = key.flatMap { k in sessions.first { $0.key == k } }
        if model.phase != .unlocked, autoRun || (keepOnLock && existing != nil) { _ = await ensureUnlocked(who, connection) }
        if model.phase == .unlocked {
            let res = resolveRefs(refs)
            let byAuto = autoRun && res.allSatisfy { $0.item.map(isAutoApproved) ?? false }
            let bySession = existing.map { Set(res.compactMap(\.grant)).isSubset(of: $0.secrets) } ?? false
            if res.allSatisfy({ $0.problem == nil }), bySession || byAuto, let values = try? values(res) {
                if let key { touch(key) }
                record(who, "Run", summary, (bySession ? "Allowed by session: " : "Allowed automatically: ") + describe(res))
                if !bySession { notify(who, "ran \(command[0]) with \(describe(res))") }
                return AgentResponse(values: values)
            }
        }
        let plan = RunPlan(command: command, program: r.program, cwd: r.cwd, env: r.env ?? [:], refs: refs)
        let decision = await approve(ApprovalRequest(kind: .run(plan), requester: who, purpose: nil, connection: connection))
        let approved: Set<String>
        switch decision {
        case .deny:
            record(who, "Run", summary, "Denied")
            return .failure("denied", "The user denied access to these secrets.")
        case let .once(s), let .session(s): approved = s
        }
        let res = resolveRefs(refs)
        if let bad = res.first(where: { $0.problem != nil }) { return .failure("notFound", "\(bad.name): \(bad.problem!)") }
        let grants = Set(res.compactMap(\.grant))
        guard grants.isSubset(of: approved) else { return .failure("denied", "The vault changed while waiting for approval. Try again.") }
        do {
            let values = try values(res)
            if case .session = decision, let key {
                var s = session(key, who)
                s.secrets.formUnion(grants)
                store(s)
            }
            record(who, "Run", summary, (decision == .once(approved) ? "Allowed once: " : "Allowed for session: ") + describe(res))
            return AgentResponse(values: values)
        } catch let e as AgentError {
            return AgentResponse(error: e)
        } catch {
            return .failure("failed", error.localizedDescription)
        }
    }

    /// Like Bitwarden Agent Access: the agent gets the login itself, for browsers it drives, APIs and commands.
    /// Grants belong to the agent process (as for `sw run`), so the MCP server and `sw get` share them.
    private func getLogin(_ r: AgentRequest, _ who: Requester, _ connection: UUID) async -> AgentResponse {
        // `sw run --domain` hands the login to the command, not to the agent, like sw:// references.
        guard allowReveal || r.command != nil else {
            return .failure("disabled", "The user doesn't let agents see passwords. Use sign_in for websites in the user's browser, or `sw run` for commands.")
        }
        let website = r.website.flatMap(AutofillController.normalizedURL)
        let query = Self.clean(r.query, max: 100)
        let itemId = r.itemId.flatMap { $0.isEmpty ? nil : $0 }
        guard website != nil || query != nil || itemId != nil else { return .failure("badRequest", "Give a website, an item_id or a query.") }
        let place = website.flatMap(URLMatcher.host(of:)) ?? query ?? itemId ?? "a login"
        let action = r.command == nil ? "Get login" : "Run"
        let key = secretKey(who)
        let existing = key.flatMap { k in sessions.first { $0.key == k } }
        if model.phase != .unlocked, autoRun || (keepOnLock && existing != nil) { _ = await ensureUnlocked(who, connection) }
        if model.phase == .unlocked {
            let matches = revealCandidates(website: website, query: query, itemId: itemId)
            if let c = matches.first(where: { existing?.revealed.contains($0.id) ?? false }) {
                if let key { touch(key) }
                record(who, action, place, "Allowed by session: " + c.displayName)
                return credentialResponse([c], website: website)
            }
            if autoRun, let c = matches.first(where: isAutoApproved) {
                record(who, action, place, "Allowed automatically: " + c.displayName)
                notify(who, "got the login \(c.displayName)")
                return credentialResponse([c], website: website)
            }
        }
        let purpose = r.command.map { "Run: " + Self.commandLine($0) } ?? r.purpose
        let decision = await approve(ApprovalRequest(kind: .reveal(website: website, query: query, itemId: itemId), requester: who,
                                                     purpose: Self.clean(purpose, max: 300), connection: connection))
        let ids: Set<String>
        switch decision {
        case .deny:
            record(who, action, place, "Denied")
            return .failure("denied", "The user denied access. Don't ask again unless the user tells you to.")
        case let .once(s), let .session(s): ids = s
        }
        guard liveConnections.contains(connection) else { return .failure("closed", "The connection closed before the user answered.") }
        let approved = ids.compactMap { model.cipher($0) }.filter(usableForSignIn).sorted { $0.displayName < $1.displayName }
        guard !approved.isEmpty else { return .failure("denied", "The user approved no logins.") }
        if case .session = decision, let key {
            var s = session(key, who)
            s.revealed.formUnion(approved.map(\.id))
            store(s)
        }
        record(who, action, place, "Revealed " + names(Set(approved.map(\.id))))
        return credentialResponse(approved, website: website)
    }

    func revealCandidates(website: String?, query: String?, itemId: String?) -> [Cipher] {
        guard model.phase == .unlocked else { return [] }
        let byId = itemId.flatMap { model.cipher($0) }.flatMap { usableForSignIn($0) ? [$0] : nil } ?? []
        return byId + loginCandidates(website: website, query: query).filter { c in !byId.contains { $0.id == c.id } }
    }

    private func credentialResponse(_ items: [Cipher], website: String?) -> AgentResponse {
        let creds = items.map { c in
            let uri = (c.login?.uris ?? []).compactMap(\.uri).first { URLMatcher.host(of: $0) != nil }
            return AgentCredential(id: c.id, title: c.displayName, username: c.login?.username, password: Self.value(c, field: "password"),
                                   totp: Self.value(c, field: "totp"), uri: uri, notes: c.notes,
                                   domain: website.flatMap(URLMatcher.host(of:)) ?? uri.flatMap(URLMatcher.host(of:)))
        }
        return AgentResponse(message: "The user approved these logins.", credentials: creds)
    }

    private func save(_ r: AgentRequest, _ who: Requester, _ connection: UUID) async -> AgentResponse {
        guard let n = r.newItem else { return .failure("badRequest", "Nothing to save.") }
        var c: Cipher
        let generated: Bool
        do { (c, generated) = try Self.makeItem(n, by: who.title) } catch let e as AgentError {
            return AgentResponse(error: e)
        } catch { return .failure("badRequest", error.localizedDescription) }
        let decision: ApprovalDecision
        if askBeforeSave {
            decision = await approve(ApprovalRequest(kind: .save(c, generated: generated), requester: who,
                                                     purpose: Self.clean(r.purpose, max: 300), connection: connection))
        } else {
            decision = await ensureUnlocked(who, connection) ? .once([]) : .deny
        }
        guard decision != .deny else {
            record(who, "Save", c.displayName, "Denied")
            return .failure("denied", "The user chose not to save this item.")
        }
        guard model.phase == .unlocked else { return .failure("locked", "Swiftwarden is locked.") }
        if let f = folderScope, model.folders.contains(where: { $0.id == f }) { c.folderId = f }
        let saved: Cipher
        do { saved = try await saveItem(c) } catch {
            record(who, "Save", c.displayName, "Failed: \(error.localizedDescription)")
            return .failure("failed", "Saving failed: \(error.localizedDescription)")
        }
        if let key = secretKey(who) {
            var s = session(key, who)
            s.secrets.formUnion(Self.fieldNames(saved).map { Self.grantKey(saved.id, $0) })
            store(s)
        }
        let lk = loginKey(who, connection)
        if usableForSignIn(saved), lk != .connection(connection) || liveConnections.contains(connection) {
            var s = session(lk, who)
            s.logins.insert(saved.id)
            store(s)
        }
        record(who, "Save", saved.displayName, generated ? "Saved with a generated password" : "Saved")
        if !askBeforeSave { notify(who, "saved “\(saved.displayName)” to your vault") }
        let field = generated || n.password != nil ? "password" : Self.fieldNames(saved).first { $0 != "username" && $0 != "notes" } ?? "notes"
        var msg = "Saved “\(saved.displayName)” to the user's vault"
        msg += generated ? " with a password Swiftwarden generated. You don't see it, but you can use it:" : ". Use it:"
        msg += " in commands as \(SecretReference(item: saved.id, field: field))"
        if saved.type == .login, !(saved.login?.uris ?? []).isEmpty { msg += ", or call sign_in with item_id \(saved.id) on the site's sign-in or sign-up page" }
        return AgentResponse(message: msg + ".", items: overview([saved.id]))
    }

    // MARK: New items

    nonisolated static let maxValue = 10000

    /// Builds the item an agent asked to save. Only new items: agents can't change or delete existing ones.
    nonisolated static func makeItem(_ n: AgentNewItem, by agent: String, now: Date = Date()) throws -> (Cipher, generated: Bool) {
        func bad(_ m: String) -> AgentError { AgentError("badRequest", m) }
        func nonEmpty(_ s: String?) -> String? { s.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
        guard let title = clean(n.title, max: 200) else { throw bad("A title is required.") }
        let username = nonEmpty(n.username), notes = nonEmpty(n.notes), totp = nonEmpty(n.totp)
        var password = nonEmpty(n.password)
        let generate = n.generatePassword ?? false
        if generate, password != nil { throw bad("Give either a password or generate_password, not both.") }
        for (label, v) in [("username", username), ("password", password), ("notes", notes)] where (v?.count ?? 0) > maxValue {
            throw bad("The \(label) is too long.")
        }
        var website: String?
        if let w = nonEmpty(n.website) {
            guard let u = AutofillController.normalizedURL(w) else { throw bad("“\(w)” isn't a website address.") }
            website = u
        }
        if let totp, TOTP(totp) == nil { throw bad("The verification code secret isn't a valid TOTP key or otpauth:// URL.") }
        let fields = (n.fields ?? [:]).compactMap { k, v -> (String, String)? in
            let name = k.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty || v.isEmpty ? nil : (name, v)
        }.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
        guard fields.count <= 20 else { throw bad("At most 20 custom fields.") }
        for (k, v) in fields where k.count > 100 || v.count > maxValue { throw bad("The field “\(k.prefix(40))” is too long.") }
        guard Set(fields.map { $0.0.lowercased() }).count == fields.count else { throw bad("Field names must be unique.") }
        if generate {
            var o = PasswordOptions()
            o.length = min(max(n.passwordLength ?? 24, 12), 128)
            o.special = true
            password = Generator.password(o)
        }
        let isLogin = username != nil || password != nil || website != nil || totp != nil
        guard isLogin || notes != nil || !fields.isEmpty else { throw bad("Nothing to save: give a password, username, website, notes or fields.") }
        var c = Cipher(type: isLogin ? .login : .secureNote)
        c.name = title
        let stamp = "Saved by \(agent) with Swiftwarden on \(now.formatted(date: .abbreviated, time: .shortened))."
        c.notes = notes.map { $0 + "\n\n" + stamp } ?? stamp
        if isLogin {
            c.login?.username = username
            c.login?.password = password
            c.login?.totp = totp
            c.login?.uris = website.map { [LoginUri(uri: $0)] }
        }
        c.fields = fields.isEmpty ? nil : fields.map { Field(name: $0.0, value: $0.1, type: .hidden) }
        return (c, generate)
    }

    nonisolated static func fieldNames(_ c: Cipher) -> [String] {
        var out: [String] = []
        if !(c.login?.password ?? "").isEmpty { out.append("password") }
        if !(c.login?.username ?? "").isEmpty { out.append("username") }
        if c.hasTotp { out.append("totp") }
        out += (c.fields ?? []).compactMap(\.name)
        if !(c.notes ?? "").isEmpty { out.append("notes") }
        return out
    }

    // MARK: Vault access rules

    /// Items agents may ever use: not deleted, not behind master password re-prompt, inside the chosen folder.
    func eligible(_ c: Cipher) -> Bool {
        guard !c.isDeleted, !c.needsReprompt else { return false }
        if let f = folderScope { return c.folderId == f }
        return true
    }

    func usableForSignIn(_ c: Cipher) -> Bool {
        eligible(c) && c.type == .login && c.canViewPassword && !((c.login?.username ?? "").isEmpty && (c.login?.password ?? "").isEmpty && !c.hasTotp)
    }

    func loginCandidates(website: String?, query: String?) -> [Cipher] {
        guard model.phase == .unlocked else { return [] }
        var out: [Cipher] = []
        if let website { out = model.matches(url: website).filter(usableForSignIn) }
        if let q = query?.trimmingCharacters(in: .whitespaces), !q.isEmpty {
            out += model.items(for: .type(.login), query: q).filter { c in usableForSignIn(c) && !out.contains { $0.id == c.id } }
        }
        return out
    }

    func searchLogins(_ q: String) -> [Cipher] {
        guard model.phase == .unlocked else { return [] }
        return Array(model.items(for: .type(.login), query: q).filter(usableForSignIn).prefix(8))
    }

    func resolveRefs(_ refs: [String: String]) -> [ResolvedRef] {
        refs.keys.sorted().map { name in
            let raw = refs[name]!
            guard let ref = SecretReference(raw) else { return ResolvedRef(name: name, ref: raw, item: nil, field: "", problem: "not a valid sw:// reference") }
            guard model.phase == .unlocked else { return ResolvedRef(name: name, ref: raw, item: nil, field: ref.field, problem: "vault is locked") }
            let pool = model.ciphers.filter(eligible)
            var hits = pool.filter { $0.id == ref.item }
            if hits.isEmpty { hits = pool.filter { ($0.name ?? "").compare(ref.item, options: [.caseInsensitive]) == .orderedSame } }
            if hits.isEmpty { return ResolvedRef(name: name, ref: raw, item: nil, field: ref.field, problem: "no item named “\(ref.item)” that agents may use") }
            if hits.count > 1 {
                return ResolvedRef(name: name, ref: raw, item: nil, field: ref.field,
                                   problem: "\(hits.count) items are named “\(ref.item)”; use the item id instead, e.g. sw://\(hits[0].id)/\(ref.field)")
            }
            let problem = Self.value(hits[0], field: ref.field) == nil ? "“\(hits[0].displayName)” has no \(ref.field)" : nil
            return ResolvedRef(name: name, ref: raw, item: hits[0], field: ref.field, problem: problem)
        }
    }

    private func values(_ res: [ResolvedRef]) throws -> [String: String] {
        var out: [String: String] = [:]
        for r in res {
            guard let c = r.item, let v = Self.value(c, field: r.field) else { throw AgentError("notFound", "\(r.name): no value") }
            out[r.name] = v
        }
        return out
    }

    nonisolated static func grantKey(_ id: String, _ field: String) -> String {
        let f = field.lowercased()
        return id + "/" + (["otp", "code"].contains(f) ? "totp" : f == "note" ? "notes" : f)
    }

    nonisolated static func fieldLabel(_ field: String) -> String {
        switch field.lowercased() {
        case "totp", "otp", "code": "verification code"
        case "private_key", "privatekey": "private key"
        case "public_key", "publickey": "public key"
        default: field
        }
    }

    nonisolated static func value(_ c: Cipher, field: String) -> String? {
        let f = field.lowercased()
        let v: String?
        switch f {
        case "password": v = c.canViewPassword ? c.login?.password : nil
        case "username": v = c.login?.username ?? c.identity?.username
        case "totp", "otp", "code": v = c.login?.totp.flatMap { TOTP($0)?.code() }
        case "notes", "note": v = c.notes
        case "url", "uri", "website": v = c.login?.uris?.first?.uri
        case "number": v = c.card?.number
        case "cvv", "cvc", "security_code": v = c.card?.code
        case "private_key", "privatekey": v = c.sshKey?.privateKey
        case "public_key", "publickey": v = c.sshKey?.publicKey
        default:
            v = (c.fields ?? []).first { ($0.type == .text || $0.type == .hidden) && ($0.name ?? "").compare(field, options: .caseInsensitive) == .orderedSame }?.value
        }
        return v.flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: Sessions

    /// One key for every session of the same agent, if the user allows sharing approvals.
    private func agentKey(_ who: Requester) -> AgentSession.Key? {
        guard shareSessions else { return nil }
        if let a = who.agent { return .agent(a.path) }
        return who.agentName != nil ? who.appPath.map { .agent($0) } : nil
    }

    /// `sign_in` grants belong to the MCP connection, i.e. one agent session.
    private func loginKey(_ who: Requester, _ connection: UUID) -> AgentSession.Key {
        agentKey(who) ?? .connection(connection)
    }

    /// `sw run` grants belong to the command line agent that ran `sw`, or to the program that started it.
    private func secretKey(_ who: Requester) -> AgentSession.Key? {
        agentKey(who) ?? who.anchor.map { AgentSession.Key.process($0.pid, $0.start) }
    }

    /// Asks the user to unlock, without asking for approval again, when the request is already allowed.
    private func ensureUnlocked(_ who: Requester, _ connection: UUID) async -> Bool {
        if model.phase == .unlocked { return true }
        _ = await approve(ApprovalRequest(kind: .unlock, requester: who, purpose: nil, connection: connection))
        return model.phase == .unlocked
    }

    private func session(_ key: AgentSession.Key, _ who: Requester) -> AgentSession {
        if let s = sessions.first(where: { $0.key == key }) { return s }
        let now = Date()
        return AgentSession(key: key, requester: who, started: now, expires: now + sessionLength, lastUsed: now)
    }

    private func store(_ s: AgentSession) {
        var s = s
        s.lastUsed = Date()
        if let i = sessions.firstIndex(where: { $0.id == s.id }) { sessions[i] = s } else { sessions.append(s) }
    }

    private func touch(_ key: AgentSession.Key) {
        if let i = sessions.firstIndex(where: { $0.key == key }) { sessions[i].lastUsed = Date() }
    }

    private func approvedItems(_ key: AgentSession.Key) -> [AgentItem] {
        guard model.phase == .unlocked, let s = sessions.first(where: { $0.key == key }) else { return [] }
        return overview(s.logins)
    }

    private func overview(_ ids: Set<String>) -> [AgentItem] {
        ids.compactMap { model.cipher($0) }.sorted { $0.displayName < $1.displayName }.map { c in
            AgentItem(id: c.id, title: c.displayName, username: c.login?.username,
                      websites: (c.login?.uris ?? []).compactMap(\.uri).filter { URLMatcher.host(of: $0) != nil }, hasTotp: c.hasTotp)
        }
    }

    func connectionClosed(_ c: UUID) {
        liveConnections.remove(c)
        end(.connection(c))
        AgentApprovals.shared.cancel(connection: c)
    }

    func end(_ key: AgentSession.Key) { sessions.removeAll { $0.key == key } }

    func revoke(_ id: UUID) { sessions.removeAll { $0.id == id } }

    func revokeAll() { sessions.removeAll() }

    func prune() {
        let now = Date()
        sessions.removeAll { s in
            if s.expires <= now { return true }
            if case .process = s.key, let a = s.requester.anchor, !isAlive(a) { return true }
            return false
        }
    }

    func vaultLocked() {
        if !keepOnLock || model.phase == .loggedOut { sessions.removeAll() }
        activity = []
        activityLoaded = false
    }

    // MARK: Activity

    private func names(_ ids: Set<String>) -> String {
        ids.compactMap { model.cipher($0) }.map(\.displayName).sorted().joined(separator: ", ")
    }

    private func describe(_ res: [ResolvedRef]) -> String {
        res.compactMap { r in r.item.map { "\($0.displayName) \(Self.fieldLabel(r.field))" } }.joined(separator: ", ")
    }

    private func record(_ who: Requester, _ action: String, _ detail: String, _ outcome: String) {
        loadActivity()
        activity.insert(AgentLogEntry(date: Date(), agent: who.title, action: action, detail: String(detail.prefix(300)), outcome: outcome), at: 0)
        activity = Array(activity.prefix(200))
        saveActivity()
    }

    func loadActivity() {
        guard !activityLoaded, let k = model.service?.keys.userKey else { return }
        activityLoaded = true
        guard let s = try? String(contentsOf: Paths.agentActivity, encoding: .utf8), let d = try? EncString(s).decrypt(key: k),
              let saved = try? JSONDecoder().decode([AgentLogEntry].self, from: d) else { return }
        activity = Array((activity + saved).prefix(200))
    }

    private func saveActivity() {
        guard activityLoaded, let k = model.service?.keys.userKey, let d = try? JSONEncoder().encode(activity),
              let e = try? EncString.encrypt(d, key: k) else { return }
        try? Data(e.description.utf8).write(to: Paths.agentActivity, options: .atomic)
    }

    func clearActivity() {
        activity = []
        try? FileManager.default.removeItem(at: Paths.agentActivity)
    }

    // MARK: Helpers

    nonisolated static func clean(_ s: String?, max: Int) -> String? {
        guard let s else { return nil }
        let t = String(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) || $0 == " " })
            .trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : String(t.prefix(max))
    }

    nonisolated static func commandLine(_ argv: [String]) -> String {
        argv.map { a in
            a.isEmpty || a.contains(where: { " \"'$`\\|&;<>()*?[]#~\n".contains($0) }) ? "'" + a.replacingOccurrences(of: "'", with: "'\\''") + "'" : a
        }.joined(separator: " ")
    }
}
