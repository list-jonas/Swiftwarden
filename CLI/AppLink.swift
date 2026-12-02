import Darwin
import Foundation

/// The connection to the Swiftwarden app this `sw` binary ships inside. Starts the app in the background if needed.
final class AppLink {
    let appURL: URL?
    let appName: String
    let socketPath: String
    private var fd: Int32 = -1

    init() {
        let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() ?? URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let contents = exe.deletingLastPathComponent().deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        if contents.lastPathComponent == "Contents", app.pathExtension == "app" {
            appURL = app
            appName = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Swiftwarden"
        } else {
            appURL = nil
            appName = "Swiftwarden"
        }
        socketPath = ProcessInfo.processInfo.environment["SWIFTWARDEN_SOCKET"] ?? AgentSocket.socketPath(appName: appName)
    }

    deinit { if fd >= 0 { close(fd) } }

    func call(_ r: AgentRequest, launch: Bool = true) throws -> AgentResponse {
        let reused = fd >= 0
        if fd < 0 { try connect(launch: launch) }
        do {
            try AgentWire.send(r, fd: fd)
            if let resp = try AgentWire.receive(AgentResponse.self, fd: fd) { return resp }
        } catch {}
        close(fd)
        fd = -1
        // `sw mcp` keeps its connection between tool calls; after the app quits or restarts it is dead. Reconnect once.
        if reused { return try call(r, launch: launch) }
        throw AgentWireError("Lost the connection to \(appName). If it was restarted or locked, try again.")
    }

    private func connect(launch: Bool) throws {
        if let c = try? AgentSocket.connect(path: socketPath) { fd = c; return }
        guard launch else { throw AgentWireError("\(appName) is not running.") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = appURL.map { ["-g", "-a", $0.path, "--args", "--background"] } ?? ["-g", "-b", "com.listjonas.swiftwarden", "--args", "--background"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        for _ in 0 ..< 60 {
            usleep(250_000)
            if let c = try? AgentSocket.connect(path: socketPath) { fd = c; return }
        }
        throw AgentWireError("\(appName) is not running and could not be started.")
    }
}

func fail(_ msg: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("sw: \(msg)\n".utf8))
    exit(code)
}
