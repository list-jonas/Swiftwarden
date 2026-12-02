import Darwin
import Foundation

/// Messages between the `sw` command line tool and the Swiftwarden app, sent over a Unix socket
/// as 4-byte big-endian length + JSON.
public enum AgentOp: String, Codable, Sendable {
    case status, requestLogins, signIn, listApproved, endSession, resolve, save
    /// Hand an approved login (username, password, current code) to the agent itself.
    case getLogin
}

/// A new vault item an agent wants to save. Agents can only add items, never change or delete existing ones.
public struct AgentNewItem: Codable, Sendable, Equatable {
    public var title: String
    public var username: String?
    public var password: String?
    public var website: String?
    public var notes: String?
    public var totp: String?
    /// Custom fields, saved as hidden fields.
    public var fields: [String: String]?
    /// Let Swiftwarden create the password, so the agent never sees it.
    public var generatePassword: Bool?
    public var passwordLength: Int?

    public init(title: String, username: String? = nil, password: String? = nil, website: String? = nil, notes: String? = nil,
                totp: String? = nil, fields: [String: String]? = nil, generatePassword: Bool? = nil, passwordLength: Int? = nil) {
        self.title = title; self.username = username; self.password = password; self.website = website; self.notes = notes
        self.totp = totp; self.fields = fields; self.generatePassword = generatePassword; self.passwordLength = passwordLength
    }
}

public struct AgentRequest: Codable, Sendable, Equatable {
    public var op: AgentOp
    public var purpose: String?
    public var website: String?
    public var query: String?
    public var itemId: String?
    public var refs: [String: String]?
    public var command: [String]?
    public var cwd: String?
    /// The absolute path `sw run` will execute.
    public var program: String?
    /// Environment the approval should show: plain `--env` values and variables that change how programs run.
    public var env: [String: String]?
    public var newItem: AgentNewItem?

    public init(op: AgentOp, purpose: String? = nil, website: String? = nil, query: String? = nil, itemId: String? = nil,
                refs: [String: String]? = nil, command: [String]? = nil, cwd: String? = nil, program: String? = nil,
                env: [String: String]? = nil, newItem: AgentNewItem? = nil) {
        self.op = op; self.purpose = purpose; self.website = website; self.query = query; self.itemId = itemId
        self.refs = refs; self.command = command; self.cwd = cwd; self.program = program; self.env = env; self.newItem = newItem
    }

    /// Variables that make interpreters, loaders or tools run extra code, so an approval prompt should show them.
    public static func isRiskyEnv(_ name: String) -> Bool {
        let n = name.uppercased()
        let exact: Set<String> = ["LD_PRELOAD", "LD_LIBRARY_PATH", "NODE_OPTIONS", "NODE_PATH", "BASH_ENV", "ENV", "ZDOTDIR", "PROMPT_COMMAND",
                                  "PYTHONSTARTUP", "PYTHONPATH", "PYTHONHOME", "PERL5OPT", "PERL5LIB", "RUBYOPT", "RUBYLIB",
                                  "GIT_SSH", "GIT_SSH_COMMAND", "GIT_EXEC_PATH", "GIT_ASKPASS", "SSH_ASKPASS", "JAVA_TOOL_OPTIONS",
                                  "_JAVA_OPTIONS", "JDK_JAVA_OPTIONS", "EDITOR", "VISUAL", "PAGER", "GIT_PAGER", "BROWSER"]
        return exact.contains(n) || n.hasPrefix("DYLD_") || n.hasPrefix("GIT_CONFIG") || n.hasPrefix("NPM_CONFIG_")
    }
}

/// What an agent may learn about an approved login. Never a password or code.
public struct AgentItem: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var username: String?
    public var websites: [String]
    public var hasTotp: Bool

    public init(id: String, title: String, username: String?, websites: [String], hasTotp: Bool) {
        self.id = id; self.title = title; self.username = username; self.websites = websites; self.hasTotp = hasTotp
    }
}

/// A login handed to the agent by `get_login` / `sw get`, after the user approved it.
public struct AgentCredential: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var username: String?
    public var password: String?
    /// The current one-time code, not the TOTP secret.
    public var totp: String?
    public var uri: String?
    public var notes: String?
    public var domain: String?

    public init(id: String, title: String, username: String?, password: String?, totp: String?, uri: String?, notes: String?, domain: String?) {
        self.id = id; self.title = title; self.username = username; self.password = password; self.totp = totp
        self.uri = uri; self.notes = notes; self.domain = domain
    }

    /// Value of a field as `sw get --field` and `sw run --env NAME=field` name it.
    public func value(_ field: String) -> String? {
        switch field.lowercased() {
        case "username", "user": username
        case "password", "pass": password
        case "totp", "otp", "code": totp
        case "uri", "url", "website": uri
        case "notes", "note": notes
        case "domain": domain
        case "credential_id", "id": id
        case "title", "name": title
        default: nil
        }
    }

    public static let fields = ["username", "password", "totp", "uri", "notes", "domain", "credential_id"]
}

public struct AgentStatus: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var locked: Bool
    public var loggedIn: Bool
    public var sessions: Int

    public init(enabled: Bool, locked: Bool, loggedIn: Bool, sessions: Int) {
        self.enabled = enabled; self.locked = locked; self.loggedIn = loggedIn; self.sessions = sessions
    }
}

public struct AgentError: Codable, Error, Sendable, Equatable {
    public var code: String
    public var message: String

    public init(_ code: String, _ message: String) { self.code = code; self.message = message }
}

public struct AgentResponse: Codable, Sendable {
    public var error: AgentError?
    public var message: String?
    public var items: [AgentItem]?
    public var values: [String: String]?
    public var status: AgentStatus?
    public var credentials: [AgentCredential]?

    public init(error: AgentError? = nil, message: String? = nil, items: [AgentItem]? = nil, values: [String: String]? = nil, status: AgentStatus? = nil,
                credentials: [AgentCredential]? = nil) {
        self.error = error; self.message = message; self.items = items; self.values = values; self.status = status
        self.credentials = credentials
    }

    public static func failure(_ code: String, _ message: String) -> AgentResponse { AgentResponse(error: AgentError(code, message)) }
}

public struct AgentWireError: Error, CustomStringConvertible {
    public var description: String
    public init(_ d: String) { description = d }
}

public enum AgentWire {
    public static let maxMessage = 4 << 20

    public static func send(_ v: some Encodable, fd: Int32) throws {
        let body = try JSONEncoder().encode(v)
        guard body.count <= maxMessage else { throw AgentWireError("message too large") }
        var len = UInt32(body.count).bigEndian
        var frame = Data(bytes: &len, count: 4)
        frame.append(body)
        try writeAll(fd, frame)
    }

    /// Returns nil when the other side closed the connection.
    public static func receive<T: Decodable>(_ t: T.Type, fd: Int32) throws -> T? {
        guard let head = try readExact(fd, 4) else { return nil }
        let len = head.withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard len <= maxMessage else { throw AgentWireError("message too large") }
        guard let body = try readExact(fd, len) else { throw AgentWireError("connection closed mid-message") }
        return try JSONDecoder().decode(T.self, from: body)
    }

    static func writeAll(_ fd: Int32, _ d: Data) throws {
        try d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            var off = 0
            while off < p.count {
                let n = Darwin.write(fd, p.baseAddress! + off, p.count - off)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw AgentWireError("write failed: \(String(cString: strerror(errno)))")
                }
                off += n
            }
        }
    }

    static func readExact(_ fd: Int32, _ count: Int) throws -> Data? {
        var out = Data(count: count)
        var off = 0
        while off < count {
            let n = out.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + off, count - off) }
            if n == 0 {
                if off == 0 { return nil }
                throw AgentWireError("connection closed mid-message")
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw AgentWireError("read failed: \(String(cString: strerror(errno)))")
            }
            off += n
        }
        return out
    }
}

public enum AgentSocket {
    public static func socketPath(appName: String) -> String {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent(appName, isDirectory: true).appendingPathComponent("agent.sock").path
    }

    static func address(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < cap else { throw AgentWireError("socket path too long: \(path)") }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.copyBytes(from: bytes)
            buf[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }

    static func noSigPipe(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    public static func connect(path: String) throws -> Int32 {
        var addr = try address(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AgentWireError("socket failed") }
        noSigPipe(fd)
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard r == 0 else {
            let e = errno
            close(fd)
            throw AgentWireError(String(cString: strerror(e)))
        }
        return fd
    }

    /// Binds a listening socket only the current user can reach.
    public static func listen(path: String) throws -> Int32 {
        var addr = try address(path)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AgentWireError("socket failed") }
        let old = umask(0o177)
        defer { umask(old) }
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard r == 0, chmod(path, 0o600) == 0, Darwin.listen(fd, 16) == 0 else {
            let e = errno
            close(fd)
            throw AgentWireError("could not listen on \(path): \(String(cString: strerror(e)))")
        }
        return fd
    }

    public static func accept(_ fd: Int32) -> Int32? {
        while true {
            let c = Darwin.accept(fd, nil, nil)
            if c >= 0 { noSigPipe(c); return c }
            if errno == EINTR || errno == ECONNABORTED { continue }
            return nil
        }
    }
}
