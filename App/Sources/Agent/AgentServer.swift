import Darwin
import Foundation
import Security
import SwiftwardenCore

/// Listens on a Unix socket in the app's 0700 support folder. Only processes of the same user that run
/// Swiftwarden's own bundled `sw` binary get an answer, so what the approval prompt shows (the command,
/// the requesting process) is what actually runs.
final class AgentServer: @unchecked Sendable {
    static let shared = AgentServer()

    static var socketPath: String { Paths.support.appendingPathComponent("agent.sock").path }
    static var helperURL: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/sw") }

    var verifyPeer: (Int32) -> pid_t? = AgentServer.verifiedHelperPid
    private var listenFD: Int32 = -1
    private var path: String?
    private let lock = NSLock()

    func start(path: String = AgentServer.socketPath) {
        lock.withLock {
            guard listenFD < 0 else { return }
            guard let fd = try? AgentSocket.listen(path: path) else { return }
            listenFD = fd
            self.path = path
            let t = Thread { [weak self] in self?.acceptLoop(fd) }
            t.name = "agent-accept"
            t.start()
        }
    }

    func stop() {
        lock.withLock {
            guard listenFD >= 0 else { return }
            shutdown(listenFD, SHUT_RDWR)
            close(listenFD)
            listenFD = -1
            if let path { unlink(path) }
        }
    }

    private var connections = 0
    static let maxConnections = 16

    private func acceptLoop(_ fd: Int32) {
        while let c = AgentSocket.accept(fd) {
            let admitted = lock.withLock {
                guard connections < Self.maxConnections else { return false }
                connections += 1
                return true
            }
            guard admitted else { close(c); continue }
            let t = Thread { [weak self] in
                self?.serve(c)
                self?.lock.withLock { self?.connections -= 1 }
            }
            t.name = "agent-connection"
            t.start()
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return }
        guard let pid = verifyPeer(fd) else {
            try? AgentWire.send(AgentResponse.failure("untrusted", "Only the sw tool inside Swiftwarden.app may connect. Run it from Swiftwarden.app/Contents/Helpers/sw."), fd: fd)
            return
        }
        let requester = Requester(chain: ProcessTree.chain(from: pid))
        let connection = UUID()
        while let req = try? AgentWire.receive(AgentRequest.self, fd: fd) {
            let resp = Self.onMain(watching: fd, connection: connection) { await AgentBroker.shared.handle(req, from: requester, connection: connection) }
            guard (try? AgentWire.send(resp, fd: fd)) != nil else { break }
        }
        Self.onMain(watching: nil, connection: connection) { AgentBroker.shared.connectionClosed(connection) }
    }

    private final class Box<T>: @unchecked Sendable { var value: T? }

    /// Runs `op` on the main actor and waits for it. While waiting, a client that hangs up (Ctrl-C, agent quit)
    /// ends its session right away, which also takes its pending approval off the screen.
    private static func onMain<T>(watching fd: Int32?, connection: UUID, _ op: @escaping @MainActor () async -> T) -> T {
        let sem = DispatchSemaphore(value: 0)
        let box = Box<T>()
        Task { @MainActor in
            box.value = await op()
            sem.signal()
        }
        var hungUp = false
        while sem.wait(timeout: .now() + 0.25) == .timedOut {
            guard let fd, !hungUp, peerClosed(fd) else { continue }
            hungUp = true
            Task { @MainActor in AgentBroker.shared.connectionClosed(connection) }
        }
        return box.value!
    }

    /// The protocol is strictly request/response, so while a request is pending the socket only becomes readable at EOF.
    private static func peerClosed(_ fd: Int32) -> Bool {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, 0) > 0 else { return false }
        if p.revents & Int16(POLLHUP | POLLERR) != 0 { return true }
        var byte: UInt8 = 0
        return recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) == 0
    }

    // MARK: Peer verification

    private static let helperRequirement: SecRequirement? = {
        var stat: SecStaticCode?
        var req: SecRequirement?
        guard SecStaticCodeCreateWithPath(helperURL as CFURL, [], &stat) == errSecSuccess, let stat,
              SecStaticCodeCheckValidity(stat, [], nil) == errSecSuccess,
              SecCodeCopyDesignatedRequirement(stat, [], &req) == errSecSuccess else { return nil }
        return req
    }()

    /// The peer's pid if its running code satisfies the designated requirement of our own bundled helper.
    /// Checked through the audit token, so a pid that is reused between the check and the lookup can't pass.
    static func verifiedHelperPid(_ fd: Int32) -> pid_t? {
        var token = audit_token_t()
        var len = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &len) == 0, let req = helperRequirement else { return nil }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], req) == errSecSuccess else { return nil }
        return pid_t(bitPattern: token.val.5)
    }
}
