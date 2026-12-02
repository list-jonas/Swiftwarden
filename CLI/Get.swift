import Foundation

/// `sw get`: hand an approved login to the caller, like `aac connect` in Bitwarden Agent Access.
/// The user approves with Touch ID; approvals last for the calling agent's session.
enum GetCommand {
    static let usage = """
    Usage: sw get (--domain DOMAIN | --id ITEM_ID | --query TEXT) [--field NAME] [--output json|text] [--purpose TEXT]

    Asks Swiftwarden for a saved login and prints it after you approve with Touch ID. Prints JSON by
    default; with --field, prints only that field (username, password, totp, uri, notes, domain,
    credential_id), so it can be piped straight into another command. Prefer `sw run`, which puts the
    login in a command's environment without printing it.

    Examples:
      sw get --domain github.com
      sw get --id 3f1c… --field password | docker login -u me --password-stdin
    """

    static func main(_ args: [String]) -> Int32 {
        var website: String?, itemId: String?, query: String?, field: String?, purpose: String?, output = "json"
        var i = 0
        func value() -> String {
            guard i + 1 < args.count else { fail("\(args[i]) needs a value", code: 2) }
            i += 1
            return args[i]
        }
        while i < args.count {
            switch args[i] {
            case "-h", "--help": print(usage); return 0
            case "--domain", "--website", "--url", "-d": website = value()
            case "--id", "--item": itemId = value()
            case "--query", "-q": query = value()
            case "--field", "-f": field = value()
            case "--output", "-o": output = value()
            case "--purpose", "-p": purpose = value()
            // Accepted for `aac connect` compatibility.
            case "--provider", "--token": _ = value()
            default: fail("unknown option \(args[i])\n\n\(usage)", code: 2)
            }
            i += 1
        }
        guard website != nil || itemId != nil || query != nil else { fail("give --domain, --id or --query\n\n\(usage)", code: 2) }
        if website != nil, itemId != nil { fail("--domain and --id are mutually exclusive", code: 2) }
        let cred = fetch(website: website, itemId: itemId, query: query, purpose: purpose)
        if let field {
            guard let v = cred.value(field) else { fail("“\(cred.title)” has no \(field)") }
            print(v)
            return 0
        }
        if output == "text" {
            for f in AgentCredential.fields { if let v = cred.value(f) { print("\(f): \(v)") } }
            return 0
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        struct Out: Encodable { let success = true; let credential: AgentCredential; let domain: String? }
        print(String(decoding: (try? enc.encode(Out(credential: cred, domain: cred.domain))) ?? Data(), as: UTF8.self))
        return 0
    }

    /// Asks the app, failing the process with its message if it refuses. `command` is shown in the approval.
    static func fetch(website: String?, itemId: String?, query: String?, purpose: String?, command: [String]? = nil) -> AgentCredential {
        let resp: AgentResponse
        do {
            resp = try AppLink().call(AgentRequest(op: .getLogin, purpose: purpose, website: website, query: query, itemId: itemId, command: command,
                                                   cwd: command == nil ? nil : FileManager.default.currentDirectoryPath))
        } catch {
            fail("\(error)")
        }
        if let e = resp.error { fail(e.message) }
        guard let cred = resp.credentials?.first else { fail("Swiftwarden returned no login") }
        return cred
    }
}
