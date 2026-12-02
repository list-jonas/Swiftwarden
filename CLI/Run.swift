import Darwin
import Foundation

/// `sw run`: start a command with `sw://` references replaced by secrets from the vault, after the user approves,
/// and hide those secrets in the command's output.
enum RunCommand {
    static let usage = """
    Usage: sw run [--env NAME=sw://item/field]... [--env-file FILE]... [--] command [args...]
           sw run (--domain DOMAIN | --id ITEM_ID) [--env NAME=field]... [--env-all] [--] command [args...]

    Starts the command with secrets from Swiftwarden in its environment. Swiftwarden asks you to
    approve with Touch ID first. Secrets that show up in the command's output are replaced with
    \(SecretMasker.placeholder).

    References look like sw://<item name or id>/<field>. Fields: password (default), username,
    totp, notes, url, or the name of a custom field. Use %2F for a slash in an item name.
    Environment variables and --env-file entries whose value is a reference are resolved too.

    With --domain or --id, Swiftwarden picks a saved login (as `sw get` does) and --env NAME=field
    maps its fields: username, password, totp, uri, notes, domain, credential_id. --env-all sets
    SW_USERNAME, SW_PASSWORD, SW_TOTP, … for every field the login has.

    Examples:
      sw run --domain db.example.com --env PGUSER=username --env PGPASSWORD=password -- psql
      sw run --id 3f1c… --env-all -- ./deploy.sh
      sw run --env GITHUB_TOKEN=sw://GitHub/token -- gh release create v1.0
      NPM_TOKEN=sw://npm/password sw run -- npm publish
      sw run --env-file .env -- npm start
    """

    static func main(_ args: [String]) -> Int32 {
        var refs: [String: String] = [:]
        var plain: [String: String] = [:]
        var command: [String] = []
        var website: String?, itemId: String?, envAll = false
        var fieldEnv: [String: String] = [:]
        var i = 0
        func assign(_ pair: String) {
            guard let eq = pair.firstIndex(of: "="), eq != pair.startIndex else { fail("--env expects NAME=VALUE, got \(pair)", code: 2) }
            let k = String(pair[..<eq]), v = String(pair[pair.index(after: eq)...])
            if SecretReference.isReference(v) { refs[k] = v } else { plain[k] = v }
        }
        while i < args.count {
            let a = args[i]
            if a == "--" { command = Array(args[(i + 1)...]); break }
            if a == "-h" || a == "--help" { print(usage); return 0 }
            if a == "--env-all" { envAll = true; i += 1; continue }
            if ["--domain", "--website", "--id", "--item"].contains(a) {
                guard i + 1 < args.count else { fail("\(a) needs a value", code: 2) }
                if a == "--id" || a == "--item" { itemId = args[i + 1] } else { website = args[i + 1] }
                i += 2
                continue
            }
            if a == "--env" || a == "-e" || a == "--env-file" {
                guard i + 1 < args.count else { fail("\(a) needs a value", code: 2) }
                if a == "--env-file" {
                    guard let text = try? String(contentsOfFile: args[i + 1], encoding: .utf8) else { fail("can't read \(args[i + 1])", code: 2) }
                    for (k, v) in DotEnv.parse(text) { assign("\(k)=\(v)") }
                } else {
                    assign(args[i + 1])
                }
                i += 2
                continue
            }
            if a.hasPrefix("--env=") { assign(String(a.dropFirst(6))); i += 1; continue }
            if a.hasPrefix("-") { fail("unknown option \(a)\n\n\(usage)", code: 2) }
            command = Array(args[i...])
            break
        }
        guard !command.isEmpty else { fail("no command given\n\n\(usage)", code: 2) }
        let byLogin = website != nil || itemId != nil
        if website != nil, itemId != nil { fail("--domain and --id are mutually exclusive", code: 2) }
        if envAll, !byLogin { fail("--env-all needs --domain or --id", code: 2) }
        if byLogin {
            // NAME=username etc. name a field of the login; other values stay plain.
            for (k, v) in plain where AgentCredential.fields.contains(v.lowercased()) {
                fieldEnv[k] = v.lowercased()
                plain[k] = nil
            }
            if fieldEnv.isEmpty, !envAll { fail("give --env NAME=field or --env-all with --domain/--id", code: 2) }
        }
        for (k, v) in ProcessInfo.processInfo.environment where SecretReference.isReference(v) && refs[k] == nil && plain[k] == nil {
            refs[k] = v
        }
        for (k, v) in refs where SecretReference(v) == nil { fail("\(k): \(v) is not a valid sw:// reference", code: 2) }

        var env = ProcessInfo.processInfo.environment
        for (k, v) in plain { env[k] = v }
        for k in refs.keys { env[k] = nil }
        guard let program = locate(command[0], path: env["PATH"]) else { fail("\(command[0]): command not found", code: 127) }
        var secrets: [String] = []
        if byLogin {
            let cred = GetCommand.fetch(website: website, itemId: itemId, query: nil, purpose: nil, command: command)
            var set: [String: String] = [:]
            if envAll { for f in AgentCredential.fields { set["SW_" + f.uppercased()] = cred.value(f) } }
            for (k, f) in fieldEnv {
                guard let v = cred.value(f) else { fail("“\(cred.title)” has no \(f)") }
                set[k] = v
            }
            for (k, v) in set { env[k] = v }
            secrets += [cred.password, cred.totp].compactMap { $0 }
        }
        if !refs.isEmpty {
            // The approval shows what will really run: the resolved program, the --env values and variables that inject code.
            var shown = plain
            for (k, v) in env where AgentRequest.isRiskyEnv(k) { shown[k] = v }
            let resp: AgentResponse
            do {
                resp = try AppLink().call(AgentRequest(op: .resolve, refs: refs, command: command, cwd: FileManager.default.currentDirectoryPath,
                                                       program: program, env: shown))
            } catch {
                fail("\(error)")
            }
            if let e = resp.error { fail(e.message) }
            guard let values = resp.values, Set(values.keys) == Set(refs.keys) else { fail("Swiftwarden returned no values") }
            for (k, v) in values {
                env[k] = v
                secrets.append(v)
            }
        }
        return spawn(program, command, env: env, secrets: secrets)
    }

    /// The executable `posix_spawnp` would pick, as an absolute path.
    static func locate(_ name: String, path: String?) -> String? {
        let fm = FileManager.default
        func usable(_ p: String) -> String? {
            var dir: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &dir), !dir.boolValue, access(p, X_OK) == 0 else { return nil }
            return URL(fileURLWithPath: p).standardizedFileURL.path
        }
        if name.contains("/") {
            return usable(name.hasPrefix("/") ? name : fm.currentDirectoryPath + "/" + name)
        }
        for dir in (path ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":", omittingEmptySubsequences: false) {
            let d = dir.isEmpty ? fm.currentDirectoryPath : String(dir)
            if let p = usable(d + "/" + name) { return p }
        }
        return nil
    }

    static func spawn(_ program: String, _ argv: [String], env: [String: String], secrets: [String]) -> Int32 {
        var out: [Int32] = [0, 0], err: [Int32] = [0, 0]
        guard pipe(&out) == 0, pipe(&err) == 0 else { fail("pipe failed") }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, out[1], 1)
        posix_spawn_file_actions_adddup2(&actions, err[1], 2)
        for fd in out + err { posix_spawn_file_actions_addclose(&actions, fd) }
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attr, &all)
        posix_spawnattr_setsigmask(&attr, &none)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

        let cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        let cEnv: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (cArgs + cEnv).forEach { free($0) } }

        for s in [SIGTERM, SIGHUP, SIGQUIT, SIGINT] { signal(s, SIG_IGN) }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, program, &actions, &attr, cArgs, cEnv)
        close(out[1])
        close(err[1])
        guard rc == 0 else { fail("\(argv[0]): \(String(cString: strerror(rc)))", code: rc == ENOENT ? 127 : 126) }

        // Ctrl-C in a terminal already reaches the child (same process group); other signals sent to sw are passed on.
        let sources = [SIGTERM, SIGHUP, SIGQUIT].map { s -> DispatchSourceSignal in
            let src = DispatchSource.makeSignalSource(signal: s, queue: .global())
            src.setEventHandler { kill(pid, s) }
            src.resume()
            return src
        }
        let group = DispatchGroup()
        for (from, to) in [(out[0], Int32(1)), (err[0], Int32(2))] {
            group.enter()
            Thread.detachNewThread {
                pump(from, to, secrets)
                group.leave()
            }
        }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        group.wait()
        sources.forEach { $0.cancel() }
        let sig = status & 0x7f
        return sig == 0 ? (status >> 8) & 0xff : 128 + sig
    }

    static func pump(_ from: Int32, _ to: Int32, _ secrets: [String]) {
        var masker = SecretMasker(secrets: secrets)
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(from, &buf, buf.count)
            if n < 0, errno == EINTR { continue }
            if n <= 0 { break }
            write(to, masker.feed(Data(buf[0 ..< n])))
        }
        write(to, masker.finish())
        close(from)
    }

    static func write(_ fd: Int32, _ d: Data) {
        d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            var off = 0
            while off < p.count {
                let n = Darwin.write(fd, p.baseAddress! + off, p.count - off)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { return }
                off += n
            }
        }
    }
}
