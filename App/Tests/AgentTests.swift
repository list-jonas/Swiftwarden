import AppKit
import SwiftwardenCore
import XCTest

final class AgentTests: AppTestCase {
    var broker: AgentBroker { .shared }
    var asked: [ApprovalRequest] = []
    var answer: ApprovalDecision = .deny
    var signedIn: [(String, String?)] = []
    var notices: [String] = []
    let me = Requester(chain: ProcessTree.chain(from: getpid()))
    let conn = UUID()

    override func setUp() async throws {
        try await super.setUp()
        Prefs.d.set(true, forKey: Prefs.agentAccess)
        broker.revokeAll()
        broker.clearActivity()
        asked = []
        answer = .deny
        signedIn = []
        broker.approve = { [unowned self] r in asked.append(r); return answer }
        broker.performSignIn = { [unowned self] c, w in signedIn.append((c.id, w)); return .success("ok") }
        broker.saveItem = { [unowned self] c in var x = c; x.id = "new\(model.ciphers.count)"; model.upsert(x); return x }
        broker.isAlive = ProcessTree.isAlive
        notices = []
        broker.notify = { [unowned self] _, text in notices.append(text) }
        model.phase = .unlocked
        var gh = item("gh", "GitHub", user: "octo", pw: "gh-secret-1", uri: "https://github.com", totp: "JBSWY3DPEHPK3PXP")
        gh.fields = [Field(name: "API token", value: "ghp_token_value", type: .hidden)]
        var guarded = item("rp", "Bank", user: "me", pw: "bank-pass", uri: "https://bank.com")
        guarded.reprompt = 1
        model.ciphers = [gh, guarded,
                         item("npm1", "npm", pw: "npm-one-pass", folder: "f1"), item("npm2", "npm", pw: "npm-two-pass"),
                         item("work", "Work GitHub", user: "w", pw: "work-pass", uri: "https://github.com", folder: "f1"),
                         item("old", "Old", pw: "old-pass", uri: "https://github.com", deleted: true)]
    }

    override func tearDown() async throws {
        broker.revokeAll()
        broker.approve = { await AgentApprovals.shared.ask($0) }
        broker.performSignIn = { await AgentSignIn.run($0, website: $1) }
        broker.saveItem = { try await AppModel.shared.save($0) }
        try await super.tearDown()
    }

    func send(_ r: AgentRequest, from who: Requester? = nil, connection: UUID? = nil) async -> AgentResponse {
        await broker.handle(r, from: who ?? me, connection: connection ?? conn)
    }

    func testOffWhenDisabledButStatusAlwaysAnswers() async {
        Prefs.d.set(false, forKey: Prefs.agentAccess)
        let r = await send(AgentRequest(op: .requestLogins, website: "github.com"))
        XCTAssertEqual(r.error?.code, "disabled")
        XCTAssertTrue(asked.isEmpty)
        let s = await send(AgentRequest(op: .status))
        XCTAssertEqual(s.status, AgentStatus(enabled: false, locked: false, loggedIn: true, sessions: 0))
    }

    func testWhichItemsAgentsMayUse() {
        let ids = { (w: String?, q: String?) in self.broker.loginCandidates(website: w, query: q).map(\.id) }
        XCTAssertEqual(Set(ids("https://github.com/login", nil)), ["gh", "work"])
        XCTAssertEqual(ids("https://bank.com", nil), [])
        XCTAssertEqual(ids(nil, "bank"), [])
        Prefs.d.set("f1", forKey: Prefs.agentFolder)
        XCTAssertEqual(ids("https://github.com/login", nil), ["work"])
        XCTAssertEqual(broker.resolveRefs(["A": "sw://npm"]).first?.item?.id, "npm1")
        model.phase = .locked
        XCTAssertEqual(ids("https://github.com/login", nil), [])
    }

    func testApprovedLoginsRevealNoSecretsAndSignInNeedsApproval() async throws {
        var r = await send(AgentRequest(op: .signIn, itemId: "gh"))
        XCTAssertEqual(r.error?.code, "notApproved")

        r = await send(AgentRequest(op: .requestLogins, purpose: "Check\u{0007} notifications", website: "github.com/login"))
        XCTAssertEqual(r.error?.code, "denied")
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked[0].purpose, "Check notifications")
        guard case let .logins(website, _) = asked[0].kind else { return XCTFail() }
        XCTAssertEqual(website, "https://github.com/login")

        answer = .session(["gh", "rp", "old"])
        r = await send(AgentRequest(op: .requestLogins, purpose: "x", website: "github.com"))
        XCTAssertNil(r.error)
        XCTAssertEqual(r.items, [AgentItem(id: "gh", title: "GitHub", username: "octo", websites: ["https://github.com"], hasTotp: true)])
        let wire = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        for secret in ["gh-secret-1", "ghp_token_value", "JBSWY3DPEHPK3PXP", "bank-pass"] { XCTAssertFalse(wire.contains(secret)) }

        r = await send(AgentRequest(op: .signIn, website: "github.com", itemId: "gh"))
        XCTAssertEqual(r.message, "ok")
        XCTAssertEqual(signedIn.first?.0, "gh")
        XCTAssertEqual(signedIn.first?.1, "github.com")
        r = await send(AgentRequest(op: .signIn, itemId: "rp"))
        XCTAssertEqual(r.error?.code, "notApproved")
        r = await send(AgentRequest(op: .signIn, itemId: "gh"), connection: UUID())
        XCTAssertEqual(r.error?.code, "notApproved", "approval belongs to one session")

        r = await send(AgentRequest(op: .listApproved))
        XCTAssertEqual(r.items?.map(\.id), ["gh"])
        XCTAssertEqual(broker.activity.first?.action, "Sign in")

        broker.connectionClosed(conn)
        r = await send(AgentRequest(op: .signIn, itemId: "gh"))
        XCTAssertEqual(r.error?.code, "notApproved")
    }

    func testLockingEndsEveryGrant() async {
        answer = .session(["gh"])
        _ = await send(AgentRequest(op: .requestLogins, purpose: "x", website: "github.com"))
        XCTAssertEqual(broker.sessions.count, 1)
        model.lock()
        XCTAssertTrue(broker.sessions.isEmpty)
        model.phase = .unlocked
        let r = await send(AgentRequest(op: .signIn, itemId: "gh"))
        XCTAssertEqual(r.error?.code, "notApproved")
    }

    func testResolvingReferences() {
        let res = broker.resolveRefs([
            "PW": "sw://GitHub", "USER": "sw://gh/username", "TOKEN": "sw://github/API%20token", "CODE": "sw://GitHub/totp",
            "DUP": "sw://npm/password", "BYID": "sw://npm2", "GONE": "sw://Old", "RP": "sw://Bank", "NOFIELD": "sw://GitHub/nope", "BAD": "nope",
        ])
        let by = Dictionary(uniqueKeysWithValues: res.map { ($0.name, $0) })
        XCTAssertEqual(by["PW"]?.item?.id, "gh")
        XCTAssertEqual(by["USER"]?.item?.id, "gh")
        XCTAssertEqual(by["TOKEN"]?.problem, nil)
        XCTAssertEqual(by["CODE"]?.problem, nil)
        XCTAssertEqual(by["BYID"]?.item?.id, "npm2")
        XCTAssertTrue(by["DUP"]?.problem?.contains("2 items") ?? false)
        XCTAssertNotNil(by["GONE"]?.problem)
        XCTAssertNotNil(by["RP"]?.problem)
        XCTAssertNotNil(by["NOFIELD"]?.problem)
        XCTAssertNotNil(by["BAD"]?.problem)
        let gh = model.cipher("gh")!
        XCTAssertEqual(AgentBroker.value(gh, field: "API TOKEN"), "ghp_token_value")
        XCTAssertEqual(AgentBroker.value(gh, field: "totp")?.count, 6)
        XCTAssertEqual(AgentBroker.value(gh, field: "password"), "gh-secret-1")
        var hidden = gh
        hidden.viewPassword = false
        XCTAssertNil(AgentBroker.value(hidden, field: "password"))
    }

    func testRunAsksUnlessTheSessionAllowedIt() async throws {
        let refs = ["TOKEN": "sw://GitHub/API token", "PW": "sw://npm2"]
        let req = AgentRequest(op: .resolve, refs: refs, command: ["npm", "publish"], cwd: "/tmp")
        var r = await send(req)
        XCTAssertEqual(r.error?.code, "denied")

        let both: Set<String> = ["gh/api token", "npm2/password"]
        answer = .once(both)
        r = await send(req)
        XCTAssertEqual(r.values, ["TOKEN": "ghp_token_value", "PW": "npm-two-pass"])
        XCTAssertEqual(asked.count, 2)
        XCTAssertTrue(broker.sessions.isEmpty, "allow once keeps nothing")

        answer = .once(["gh/api token"])
        r = await send(req)
        XCTAssertEqual(r.error?.code, "denied", "every resolved value must be approved")

        answer = .session(both)
        r = await send(req)
        XCTAssertNotNil(r.values)
        XCTAssertEqual(broker.sessions.count, 1)
        answer = .deny
        r = await send(AgentRequest(op: .resolve, refs: ["T": "sw://GitHub/API token"], command: ["other"]))
        XCTAssertEqual(r.values, ["T": "ghp_token_value"])
        XCTAssertEqual(asked.count, 4, "session grant answered without asking")
        r = await send(AgentRequest(op: .resolve, refs: ["T": "sw://Work GitHub"], command: ["other"]))
        XCTAssertEqual(r.error?.code, "denied", "items outside the grant still ask")
        r = await send(AgentRequest(op: .resolve, refs: ["T": "sw://GitHub/password"], command: ["other"]))
        XCTAssertEqual(r.error?.code, "denied", "other fields of a granted item still ask")
        XCTAssertEqual(asked.count, 6)

        guard case let .run(plan) = asked[0].kind else { return XCTFail() }
        XCTAssertEqual(plan.command, ["npm", "publish"])
        XCTAssertEqual(plan.cwd, "/tmp")
    }

    func testRunSessionsEndWithTheirProcess() async {
        answer = .session(["npm2/password"])
        _ = await send(AgentRequest(op: .resolve, refs: ["A": "sw://npm2"], command: ["x"]))
        XCTAssertEqual(broker.sessions.count, 1)
        broker.prune()
        XCTAssertEqual(broker.sessions.count, 1)
        broker.isAlive = { _ in false }
        broker.prune()
        XCTAssertTrue(broker.sessions.isEmpty)
    }

    func testSessionsExpire() async {
        Prefs.d.set(1, forKey: Prefs.agentSessionHours)
        answer = .session(["gh"])
        _ = await send(AgentRequest(op: .requestLogins, purpose: "x", website: "github.com"))
        let s = broker.sessions[0]
        XCTAssertEqual(s.expires.timeIntervalSince(s.started), 3600, accuracy: 1)
        broker.sessions[0].expires = Date(timeIntervalSinceNow: -1)
        let r = await send(AgentRequest(op: .signIn, itemId: "gh"))
        XCTAssertEqual(r.error?.code, "notApproved")
    }

    func testSignInFieldPlan() {
        typealias F = AgentSignIn.Field
        func plan(_ f: [F], user: Bool = true, pass: Bool = true, code: Bool = false) -> [String] {
            AgentSignIn.plan(f, hasUser: user, hasPassword: pass, hasCode: code).map { "\($0.0):\($0.1)" }
        }
        let email = F(kind: .email, secure: false), pw = F(kind: .password, secure: true), text = F(kind: .unknown, secure: false)
        let otp = F(kind: .totp, secure: false), search = F(kind: .unknown, secure: false)
        XCTAssertEqual(plan([email, pw]), ["0:username", "1:password"])
        XCTAssertEqual(plan([search, text, pw]), ["1:username", "2:password"])
        XCTAssertEqual(plan([email]), ["0:username"])
        XCTAssertEqual(plan([otp], code: true), ["0:code"])
        XCTAssertEqual(plan([otp], code: false), [])
        XCTAssertEqual(plan([F(kind: .password, secure: false)]), [], "never fill a password into a plain text field")
        XCTAssertEqual(plan([email, pw], user: false), ["1:password"])
        XCTAssertEqual(plan([email, pw, pw]), ["0:username", "1:password", "2:password"], "sign-up form with confirmation")
        XCTAssertEqual(plan([pw, pw, pw]), ["0:password"], "change-password forms only get the first field")
    }

    func testSignInOnlyOnTheItemsSite() {
        let gh = model.cipher("gh")!
        XCTAssertTrue(AgentSignIn.pageMatches(gh, page: "https://github.com/login", website: nil, defaultMatch: .domain))
        XCTAssertTrue(AgentSignIn.pageMatches(gh, page: "https://github.com/session", website: "github.com", defaultMatch: .domain))
        XCTAssertFalse(AgentSignIn.pageMatches(gh, page: "https://github.com.evil.io/login", website: nil, defaultMatch: .domain))
        XCTAssertFalse(AgentSignIn.pageMatches(gh, page: "https://github.com/login", website: "gitlab.com", defaultMatch: .domain))
        XCTAssertFalse(AgentSignIn.pageMatches(model.cipher("npm2")!, page: "https://npmjs.com", website: nil, defaultMatch: .domain))
        XCTAssertTrue(AgentSignIn.isSecureEnough(gh, "https://github.com"))
        XCTAssertFalse(AgentSignIn.isSecureEnough(gh, "http://github.com/login"))
        let intranet = item("i", "Router", pw: "x", uri: "http://192.168.1.1")
        XCTAssertTrue(AgentSignIn.isSecureEnough(intranet, "http://192.168.1.1/login"))
    }

    func testRecognizesAgents() {
        func node(_ path: String, _ args: [String] = []) -> ProcessNode { ProcessNode(pid: 1, ppid: 0, start: 0, path: path, args: args) }
        XCTAssertEqual(ProcessTree.agentName(node("/Users/a/.local/share/claude/versions/2.1.0/claude")), "Claude Code")
        XCTAssertEqual(ProcessTree.agentName(node("/opt/homebrew/bin/node", ["node", "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js"])), "Claude Code")
        XCTAssertEqual(ProcessTree.agentName(node("/Applications/Claude.app/Contents/MacOS/Claude")), "Claude")
        XCTAssertEqual(ProcessTree.agentName(node("/opt/homebrew/bin/codex")), "Codex")
        XCTAssertNil(ProcessTree.agentName(node("/bin/zsh")))
        XCTAssertNil(ProcessTree.agentName(node("/opt/homebrew/bin/node", ["node", "server.js"])))
        XCTAssertTrue(ProcessTree.ownsSession(node("/opt/homebrew/bin/codex")))
        XCTAssertFalse(ProcessTree.ownsSession(node("/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper")))
        let inEditor = Requester(chain: [node("/x/sw"), ProcessNode(pid: 7, ppid: 1, start: 0, path: "/bin/zsh", args: []),
                                         node("/Applications/Cursor.app/Contents/MacOS/Cursor")])
        XCTAssertEqual(inEditor.agentName, "Cursor")
        XCTAssertEqual(inEditor.anchor?.pid, 7, "an editor's terminal shell owns the session, not the whole editor")

        let chain = ProcessTree.chain(from: getpid())
        XCTAssertEqual(chain.first?.pid, getpid())
        XCTAssertFalse(chain.first?.path.isEmpty ?? true)
        XCTAssertFalse(ProcessTree.arguments(getpid()).isEmpty)
        XCTAssertTrue(ProcessTree.isAlive(chain[0]))
        XCTAssertFalse(ProcessTree.isAlive(ProcessNode(pid: getpid(), ppid: 0, start: 1, path: "", args: [])))
        XCTAssertEqual(AgentBroker.commandLine(["gh", "api", "a b", "it's"]), #"gh api 'a b' 'it'\''s'"#)
    }

    func testServerAnswersOnlyVerifiedPeers() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swa-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("a.sock").path
        let server = AgentServer()
        server.start(path: path)
        defer { server.stop() }

        func ask(_ r: AgentRequest) async throws -> AgentResponse? {
            try await Task.detached {
                let fd = try AgentSocket.connect(path: path)
                defer { close(fd) }
                try AgentWire.send(r, fd: fd)
                return try AgentWire.receive(AgentResponse.self, fd: fd)
            }.value
        }
        var r = try await ask(AgentRequest(op: .status))
        XCTAssertEqual(r?.error?.code, "untrusted", "the test runner isn't the bundled sw")
        server.verifyPeer = { _ in getpid() }
        r = try await ask(AgentRequest(op: .status))
        XCTAssertEqual(r?.status?.enabled, true)
        XCTAssertEqual(r?.status?.locked, false)
    }

    func testLateApprovalAfterDisconnectGrantsNothing() async {
        broker.approve = { [unowned self] _ in broker.connectionClosed(conn); return .session(["gh"]) }
        let r = await send(AgentRequest(op: .requestLogins, purpose: "x", website: "github.com"))
        XCTAssertEqual(r.error?.code, "closed")
        XCTAssertTrue(broker.sessions.isEmpty)
    }

    func testNewItemsAreBuiltCarefully() throws {
        let (login, generated) = try AgentBroker.makeItem(AgentNewItem(title: " Staging user ", username: "qa@x.com", website: "staging.example.com",
                                                                       generatePassword: true, passwordLength: 4), by: "Codex")
        XCTAssertTrue(generated)
        XCTAssertEqual(login.type, .login)
        XCTAssertEqual(login.name, "Staging user")
        XCTAssertEqual(login.login?.password?.count, 12, "generated passwords are at least 12 characters")
        XCTAssertEqual(login.login?.uris?.first?.uri, "https://staging.example.com")
        XCTAssertTrue(login.notes?.hasPrefix("Saved by Codex with Swiftwarden") ?? false)

        let (note, _) = try AgentBroker.makeItem(AgentNewItem(title: "Stripe", notes: "test mode", fields: ["API key": "sk_test_1", "Empty": ""]), by: "A")
        XCTAssertEqual(note.type, .secureNote)
        XCTAssertEqual(note.fields?.map(\.name), ["API key"])
        XCTAssertEqual(note.fields?.first?.type, .hidden)
        XCTAssertTrue(note.notes?.hasPrefix("test mode\n\nSaved by A") ?? false)

        for bad in [AgentNewItem(title: "  "), AgentNewItem(title: "x"), AgentNewItem(title: "x", password: "a", generatePassword: true),
                    AgentNewItem(title: "x", website: "not a site"), AgentNewItem(title: "x", totp: "%%%"),
                    AgentNewItem(title: "x", fields: ["a": "1", "A": "2"])] {
            XCTAssertThrowsError(try AgentBroker.makeItem(bad, by: "A"))
        }
    }

    func testSavingAddsOnlyNewItemsAndLetsTheAgentUseThem() async throws {
        let item = AgentNewItem(title: "Test user", username: "qa@example.com", website: "https://github.com", generatePassword: true)
        var r = await send(AgentRequest(op: .save, newItem: item))
        XCTAssertEqual(r.error?.code, "denied")
        XCTAssertEqual(model.ciphers.count, 6)

        answer = .once([])
        r = await send(AgentRequest(op: .save, newItem: item))
        XCTAssertNil(r.error)
        let saved = try XCTUnwrap(model.cipher(r.items?.first?.id))
        let pw = try XCTUnwrap(saved.login?.password)
        let wire = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        XCTAssertFalse(wire.contains(pw), "a generated password never goes back to the agent")
        XCTAssertTrue(r.message?.contains("sw://\(saved.id)/password") ?? false)
        guard case let .save(preview, generated) = asked.last?.kind else { return XCTFail() }
        XCTAssertTrue(generated)
        XCTAssertEqual(preview.login?.password, pw, "the user confirms exactly what gets saved")

        signedIn = []
        r = await send(AgentRequest(op: .signIn, itemId: saved.id))
        XCTAssertEqual(signedIn.first?.0, saved.id, "the saving session may sign in with it")
        r = await send(AgentRequest(op: .resolve, refs: ["P": "sw://\(saved.id)"], command: ["x"]))
        XCTAssertEqual(r.values?["P"], pw, "and use it in commands without asking again")
        XCTAssertEqual(asked.count, 2)
        XCTAssertEqual(broker.activity.map(\.action), ["Run", "Sign in", "Save", "Save"])
        XCTAssertEqual(broker.activity[2].outcome, "Saved with a generated password")
    }

    var claude: Requester {
        Requester(chain: [ProcessNode(pid: 1, ppid: 0, start: 0, path: "/x/sw", args: []),
                          ProcessTree.node(getpid()).map { ProcessNode(pid: $0.pid, ppid: $0.ppid, start: $0.start, path: "/Users/a/.local/bin/claude", args: []) }!])
    }

    func testAutoApprovedFolderSkipsThePrompt() async {
        Prefs.d.set("f1", forKey: Prefs.agentAutoFolder)
        var r = await send(AgentRequest(op: .requestLogins, purpose: "x", website: "github.com"))
        XCTAssertTrue(asked.isEmpty)
        XCTAssertEqual(r.items?.map(\.id), ["work"], "only items in the chosen folder, never the others")
        XCTAssertEqual(notices.count, 1)
        r = await send(AgentRequest(op: .signIn, itemId: "work"), connection: UUID())
        XCTAssertEqual(r.message, "ok", "auto-approved logins work from any session")
        r = await send(AgentRequest(op: .signIn, itemId: "gh"), connection: UUID())
        XCTAssertEqual(r.error?.code, "notApproved")

        r = await send(AgentRequest(op: .resolve, refs: ["P": "sw://npm1"], command: ["x"]))
        XCTAssertEqual(r.error?.code, "denied", "commands still ask unless that is turned on too")
        Prefs.d.set(true, forKey: Prefs.agentAutoRun)
        r = await send(AgentRequest(op: .resolve, refs: ["P": "sw://npm1"], command: ["x"]))
        XCTAssertEqual(r.values, ["P": "npm-one-pass"])
        r = await send(AgentRequest(op: .resolve, refs: ["P": "sw://npm1", "Q": "sw://npm2"], command: ["x"]))
        XCTAssertEqual(r.error?.code, "denied", "one item outside the folder means asking")
        Prefs.d.set(false, forKey: Prefs.agentAutoSignIn)
        r = await send(AgentRequest(op: .signIn, itemId: "work"), connection: UUID())
        XCTAssertEqual(r.error?.code, "notApproved")
    }

    func testSavingWithoutAsking() async {
        Prefs.d.set(false, forKey: Prefs.agentAskBeforeSave)
        let r = await send(AgentRequest(op: .save, newItem: AgentNewItem(title: "Key", fields: ["API key": "k_1"])))
        XCTAssertNil(r.error)
        XCTAssertTrue(asked.isEmpty)
        XCTAssertEqual(notices.count, 1)
        XCTAssertNotNil(model.cipher(r.items?.first?.id))
    }

    func testSharingApprovalsBetweenSessionsOfOneAgent() async {
        answer = .session(["gh"])
        _ = await send(AgentRequest(op: .requestLogins, purpose: "x", website: "github.com"), from: claude)
        var r = await send(AgentRequest(op: .signIn, itemId: "gh"), from: claude, connection: UUID())
        XCTAssertEqual(r.error?.code, "notApproved", "separate sessions by default")
        broker.revokeAll()
        Prefs.d.set(true, forKey: Prefs.agentShareSessions)
        _ = await send(AgentRequest(op: .requestLogins, purpose: "x", website: "github.com"), from: claude)
        broker.connectionClosed(conn)
        r = await send(AgentRequest(op: .signIn, itemId: "gh"), from: claude, connection: UUID())
        XCTAssertEqual(r.message, "ok", "another session of the same agent, after the first one ended")
        r = await send(AgentRequest(op: .signIn, itemId: "gh"), connection: UUID())
        XCTAssertEqual(r.error?.code, "notApproved", "other programs don't share it")
    }

    func testKeepingApprovalsWhileLockedOnlyAsksToUnlock() async {
        let vault = model.ciphers
        broker.approve = { [unowned self] req in
            asked.append(req)
            if case .unlock = req.kind { model.phase = .unlocked; model.ciphers = vault; return .once([]) }
            return answer
        }
        answer = .session(["gh"])
        _ = await send(AgentRequest(op: .requestLogins, purpose: "x", website: "github.com"))
        model.lock()
        XCTAssertTrue(broker.sessions.isEmpty, "locking ends approvals by default")

        Prefs.d.set(true, forKey: Prefs.agentKeepOnLock)
        model.phase = .unlocked
        model.ciphers = vault
        _ = await send(AgentRequest(op: .requestLogins, purpose: "x", website: "github.com"))
        model.lock()
        XCTAssertEqual(broker.sessions.count, 1)
        asked = []
        let r = await send(AgentRequest(op: .signIn, itemId: "gh"))
        XCTAssertEqual(r.message, "ok")
        guard asked.count == 1, case .unlock = asked[0].kind else { return XCTFail("expected only an unlock prompt") }
        model.logout()
        XCTAssertTrue(broker.sessions.isEmpty, "logging out always ends approvals")
    }
}
