import Foundation

/// `sw mcp`: a Model Context Protocol server on stdin/stdout. Its tools let an agent get signed in to websites
/// with logins the user approves, either filled by Swiftwarden (the agent never sees the password) or handed
/// to the agent itself (`get_login`, like Bitwarden Agent Access).
final class MCPServer {
    private let link = AppLink()
    private let work = DispatchQueue(label: "sw.mcp.tools")
    private let outLock = NSLock()
    private let pending = DispatchGroup()

    static let instructions = """
    Swiftwarden is the user's password manager. Use it whenever you need a login or secret, and to save credentials you create. \
    The user approves each request with Touch ID; approvals last for your session.
    Getting a login:
    - get_login(website or item_id, purpose) returns username, password and the current verification code. Use it for \
    browsers you drive yourself (Playwright, Puppeteer, headless or test browsers, in-app previews), APIs and anything else. \
    Type the values into the page yourself and don't repeat them in your replies.
    - For commands, prefer `sw run --domain <site> --env NAME=password -- <command>` (or `sw run --env NAME=sw://<item>/<field> -- …`), \
    which puts the secret in the command's environment without it entering your context.
    - Alternatively, in the user's own visible browser (Safari, Chrome, Arc, Firefox, Edge, Brave): open the sign-in page as the active tab, \
    call request_logins, then sign_in with an approved item_id; Swiftwarden fills the form itself and you never see the password. \
    If sign_in says no tab shows the sign-in page, use get_login instead.
    Call end_session when you no longer need the logins.
    Saving: when you create an API key, token, test account or other credential, call save_item so it lands in the user's vault. \
    For new accounts, set generate_password and let Swiftwarden create the password, then fill the sign-up form with sign_in. \
    When a command prints a new secret, pipe it into `sw save --title "…"` instead of reading it yourself.
    Never ask the user to type or paste a password into the chat.
    """

    static let tools: [[String: Any]] = [
        [
            "name": "get_login",
            "title": "Get login",
            "description": "Get a saved login for a website: username, password, current verification code (TOTP), uri and notes. The user approves with Touch ID; approval lasts for this session, so later calls for the same login don't ask again. Use it to sign in with a browser you drive yourself, or for APIs and tools. For shell commands prefer `sw run --domain <site> --env NAME=password -- <command>`, which keeps the password out of your context.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "website": ["type": "string", "description": "URL or domain the login is for, e.g. https://github.com/login or github.com."],
                    "item_id": ["type": "string", "description": "id of a specific vault item, e.g. from request_logins or save_item."],
                    "query": ["type": "string", "description": "Search text when the login isn't saved for the website."],
                    "purpose": ["type": "string", "description": "One short sentence the user will see about why you need it."],
                ],
                "required": ["purpose"],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "request_logins",
            "title": "Request logins",
            "description": "Ask the user to approve saved logins for a website. Swiftwarden shows the request with matching logins and the user approves with Touch ID. Returns the approved logins' id, title, username, websites and whether they have a verification code, never passwords or codes. Approval lasts for this session.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "website": ["type": "string", "description": "URL or domain of the sign-in page, e.g. https://github.com/login."],
                    "purpose": ["type": "string", "description": "One short sentence the user will see about why you need to sign in."],
                    "query": ["type": "string", "description": "Optional search text when the login isn't saved for this website."],
                ],
                "required": ["website", "purpose"],
            ],
            "annotations": ["readOnlyHint": false, "openWorldHint": false],
        ],
        [
            "name": "sign_in",
            "title": "Sign in",
            "description": "Fill an approved login into the browser tab that shows its sign-in page, submit it and report whether the page moved on. Fills the username, the password and, on verification code pages, the current one-time code, whichever fields the page shows. The sign-in page must be the active tab of a browser window and its address must match the login's saved website. Swiftwarden briefly brings the browser to the front. If the sign-in doesn't go through, the fields are cleared.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "item_id": ["type": "string", "description": "id of a login returned by request_logins."],
                    "website": ["type": "string", "description": "Optional: the site you expect to sign in to. Swiftwarden refuses if the page is on another site."],
                ],
                "required": ["item_id"],
            ],
            "annotations": ["readOnlyHint": false, "openWorldHint": true],
        ],
        [
            "name": "save_item",
            "title": "Save item",
            "description": "Save a new item in the user's vault, after the user confirms it. Use it for credentials you create: API keys, tokens, test accounts, database passwords. Set generate_password to let Swiftwarden create a strong password you never see; you can still type it into a website with sign_in (sign-up forms with a password confirmation field work too) or pass it to a command with `sw run`. Items with a username, password or website are saved as logins, others as secure notes. This can only add items, never change or delete existing ones.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "title": ["type": "string", "description": "Name of the item, e.g. \"Stripe test API key\" or \"Staging test user\"."],
                    "username": ["type": "string"],
                    "password": ["type": "string", "description": "A secret you already have. Leave out and set generate_password for new passwords."],
                    "generate_password": ["type": "boolean", "description": "Let Swiftwarden generate the password. You won't see it."],
                    "password_length": ["type": "integer", "minimum": 12, "maximum": 128, "description": "Length of a generated password (default 24)."],
                    "website": ["type": "string", "description": "Where the credential is used, e.g. https://staging.example.com. Needed for sign_in."],
                    "notes": ["type": "string"],
                    "totp": ["type": "string", "description": "TOTP secret or otpauth:// URL, for accounts with two-step login."],
                    "fields": ["type": "object", "additionalProperties": ["type": "string"], "description": "Extra secret fields by name, e.g. {\"API key\": \"…\", \"Client ID\": \"…\"}."],
                    "purpose": ["type": "string", "description": "One short sentence the user sees about what this is."],
                ],
                "required": ["title"],
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": false],
        ],
        [
            "name": "list_approved_logins",
            "title": "List approved logins",
            "description": "List the logins the user approved for this session (id, title, username, websites).",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "end_session",
            "title": "End session",
            "description": "Give up access to all approved logins. Call this when your task is done.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": ["readOnlyHint": false, "idempotentHint": true],
        ],
    ]

    func run() -> Never {
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            guard let data = line.data(using: .utf8), let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
                continue
            }
            handle(msg)
        }
        pending.wait()
        exit(0)
    }

    private func handle(_ msg: [String: Any]) {
        let id = msg["id"]
        guard let method = msg["method"] as? String else { return }
        let params = msg["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            let version = Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0]
            reply(id, [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "swiftwarden", "title": link.appName, "version": Self.version],
                "instructions": Self.instructions,
            ])
        case "ping":
            reply(id, [String: Any]())
        case "tools/list":
            reply(id, ["tools": Self.tools])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            pending.enter()
            work.async {
                self.reply(id, self.call(name, args))
                self.pending.leave()
            }
        default:
            if id != nil, !(id is NSNull) { send(["jsonrpc": "2.0", "id": id!, "error": ["code": -32601, "message": "Method not found: \(method)"]]) }
        }
    }

    private func call(_ name: String, _ a: [String: Any]) -> [String: Any] {
        let req: AgentRequest
        switch name {
        case "request_logins":
            req = AgentRequest(op: .requestLogins, purpose: a["purpose"] as? String, website: a["website"] as? String, query: a["query"] as? String)
        case "sign_in":
            req = AgentRequest(op: .signIn, website: a["website"] as? String, itemId: a["item_id"] as? String)
        case "get_login":
            req = AgentRequest(op: .getLogin, purpose: a["purpose"] as? String, website: a["website"] as? String, query: a["query"] as? String,
                               itemId: a["item_id"] as? String)
        case "list_approved_logins":
            req = AgentRequest(op: .listApproved)
        case "end_session":
            req = AgentRequest(op: .endSession)
        case "save_item":
            guard let title = a["title"] as? String else { return toolResult("title is required.", error: true) }
            let fields = (a["fields"] as? [String: Any])?.compactMapValues { $0 as? String }
            req = AgentRequest(op: .save, purpose: a["purpose"] as? String, newItem: AgentNewItem(
                title: title, username: a["username"] as? String, password: a["password"] as? String, website: a["website"] as? String,
                notes: a["notes"] as? String, totp: a["totp"] as? String, fields: fields,
                generatePassword: a["generate_password"] as? Bool, passwordLength: (a["password_length"] as? NSNumber)?.intValue))
        default:
            return toolResult("Unknown tool \(name).", error: true)
        }
        do {
            let resp = try link.call(req, launch: [.requestLogins, .save, .getLogin].contains(req.op))
            if let e = resp.error { return toolResult(e.message, error: true) }
            var text = resp.message ?? ""
            if let items = resp.items {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                enc.keyEncodingStrategy = .convertToSnakeCase
                let json = (try? enc.encode(items)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
                text += (text.isEmpty ? "" : "\n") + (items.isEmpty ? "No approved logins." : json)
            }
            if let creds = resp.credentials {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                enc.keyEncodingStrategy = .convertToSnakeCase
                text = (try? enc.encode(creds)).map { String(decoding: $0, as: UTF8.self) } ?? text
            }
            return toolResult(text.isEmpty ? "Done." : text, error: false)
        } catch {
            return toolResult("\(error)", error: true)
        }
    }

    private func toolResult(_ text: String, error: Bool) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": error]
    }

    private func reply(_ id: Any?, _ result: [String: Any]) {
        guard let id, !(id is NSNull) else { return }
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func send(_ obj: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        outLock.withLock { FileHandle.standardOutput.write(data) }
    }

    static var version: String { "1" }
    static let protocolVersions = ["2025-06-18", "2025-11-25", "2025-03-26", "2024-11-05"]
}
