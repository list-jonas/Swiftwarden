import Foundation

let usage = """
sw: give AI agents and scripts access to Swiftwarden logins and secrets, with your approval.

Usage:
  sw get --domain DOMAIN | --id ID          Get an approved login as JSON (username, password, current code)
  sw run [options] -- command [args...]   Run a command with sw:// secrets or a login in its environment
  sw save --title TITLE [options]          Save a new item; the secret comes from standard input
  sw mcp                                   Start the MCP server for AI agents (stdin/stdout)
  sw status                                Show whether Swiftwarden is running, unlocked and accepting agents

Add to Claude Code:  claude mcp add swiftwarden -- "\(Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? "sw")" mcp

Run `sw get --help`, `sw run --help` or `sw save --help` for details.
"""

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "get", "connect":
    exit(GetCommand.main(Array(args.dropFirst())))
case "run":
    exit(RunCommand.main(Array(args.dropFirst())))
case "save":
    exit(SaveCommand.main(Array(args.dropFirst())))
case "mcp":
    MCPServer().run()
case "status":
    let link = AppLink()
    guard let s = (try? link.call(AgentRequest(op: .status), launch: false))?.status else {
        print("\(link.appName) is not running.")
        exit(1)
    }
    print("\(link.appName): \(!s.loggedIn ? "logged out" : s.locked ? "locked" : "unlocked")")
    print("Agent access: \(s.enabled ? "on" : "off (turn it on in Settings → Agents)")")
    print("Active agent sessions: \(s.sessions)")
    exit(s.enabled && s.loggedIn ? 0 : 1)
case "help", "-h", "--help", nil:
    print(usage)
default:
    fail("unknown command \(args[0])\n\n\(usage)", code: 2)
}
