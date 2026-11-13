import AppKit
import Darwin

struct ProcessNode: Hashable {
    let pid: pid_t
    let ppid: pid_t
    let start: Double
    let path: String
    let args: [String]

    var name: String { (path as NSString).lastPathComponent }
}

enum ProcessTree {
    static func node(_ pid: pid_t) -> ProcessNode? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let tv = info.kp_proc.p_starttime
        let start = Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000
        var buf = [CChar](repeating: 0, count: 4096)
        let path = proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : comm(info)
        return ProcessNode(pid: pid, ppid: info.kp_eproc.e_ppid, start: start, path: path, args: arguments(pid))
    }

    private static func comm(_ info: kinfo_proc) -> String {
        withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// argv of a process the current user owns (KERN_PROCARGS2: argc, exec path, argv, env).
    static func arguments(_ pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = buf.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }
        while i < size, buf[i] == 0 { i += 1 }
        var out: [String] = []
        while out.count < argc, i < size {
            let s = i
            while i < size, buf[i] != 0 { i += 1 }
            out.append(String(decoding: buf[s ..< i], as: UTF8.self))
            i += 1
        }
        return out
    }

    /// The process and its parents, nearest first, stopping before launchd.
    static func chain(from pid: pid_t, limit: Int = 24) -> [ProcessNode] {
        var out: [ProcessNode] = []
        var cur = pid
        while cur > 1, out.count < limit, let n = node(cur) {
            out.append(n)
            cur = n.ppid
        }
        return out
    }

    static func isAlive(_ n: ProcessNode) -> Bool { node(n.pid)?.start == n.start }

    /// Command line agents own their sessions. Apps are only named: their helper processes host many terminals and extensions.
    static let knownAgents: [(match: (ProcessNode) -> Bool, name: String, ownsSession: Bool)] = {
        func exe(_ names: String...) -> (ProcessNode) -> Bool { { n in !n.path.contains(".app/") && names.contains(n.name.lowercased()) } }
        func app(_ bundle: String) -> (ProcessNode) -> Bool { { n in n.path.contains("/\(bundle).app/") } }
        func script(_ marker: String) -> (ProcessNode) -> Bool {
            { n in ["node", "bun", "deno", "python", "python3"].contains(n.name.lowercased()) && n.args.dropFirst().prefix(2).contains { $0.contains(marker) } }
        }
        return [
            (exe("claude"), "Claude Code", true), (script("claude"), "Claude Code", true), (app("Claude"), "Claude", false),
            (exe("codex"), "Codex", true), (script("codex"), "Codex", true), (app("Codex"), "Codex", false), (app("ChatGPT"), "ChatGPT", false),
            (exe("cursor-agent"), "Cursor Agent", true), (app("Cursor"), "Cursor", false),
            (exe("gemini"), "Gemini CLI", true), (script("gemini"), "Gemini CLI", true),
            (exe("opencode"), "OpenCode", true), (exe("aider"), "Aider", true), (exe("goose"), "Goose", true), (exe("amp"), "Amp", true),
            (script("amp"), "Amp", true), (exe("copilot"), "Copilot CLI", true), (exe("droid"), "Droid", true), (exe("crush"), "Crush", true),
            (app("Windsurf"), "Windsurf", false), (app("Zed"), "Zed", false), (app("Visual Studio Code"), "VS Code", false), (app("T3 Code"), "T3 Code", false),
        ]
    }()

    static func agentName(_ n: ProcessNode) -> String? { knownAgents.first { $0.match(n) }?.name }

    static func ownsSession(_ n: ProcessNode) -> Bool { knownAgents.first { $0.match(n) }?.ownsSession ?? false }
}

/// Who is asking, worked out from the kernel's view of the process tree, never from what the client claims.
struct Requester: Hashable {
    let chain: [ProcessNode]
    let agentName: String?
    let agent: ProcessNode?
    let appName: String?
    let appPath: String?

    init(chain: [ProcessNode]) {
        self.chain = chain
        let parents = chain.dropFirst()
        agent = parents.first(where: ProcessTree.ownsSession)
        agentName = agent.flatMap(ProcessTree.agentName) ?? parents.lazy.compactMap(ProcessTree.agentName).first
        let gui = parents.lazy.compactMap { n -> (String, String?)? in
            guard let a = NSRunningApplication(processIdentifier: n.pid), a.bundleIdentifier != nil else { return nil }
            return (a.localizedName ?? n.name, a.bundleURL?.path)
        }.first
        appName = gui?.0
        appPath = gui?.1
    }

    var title: String { agentName ?? appName ?? chain.dropFirst().first?.name ?? "A program" }

    /// The process a session belongs to: the command line agent if we know it, else the program that started `sw`.
    var anchor: ProcessNode? { agent ?? chain.dropFirst().first }

    var detail: String {
        let names = chain.dropFirst().prefix(5).map(\.name)
        var s = names.joined(separator: " ← ")
        if let appName, !names.contains(appName) { s += " · \(appName)" }
        return s
    }

    var icon: NSImage {
        if let appPath { return NSWorkspace.shared.icon(forFile: appPath) }
        return NSWorkspace.shared.icon(for: .unixExecutable)
    }
}
