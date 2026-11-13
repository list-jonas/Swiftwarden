import Foundation
@testable import SwiftwardenCore
import XCTest

final class AgentTests: XCTestCase {
    func testSecretReferences() {
        XCTAssertEqual(SecretReference("sw://GitHub/password"), SecretReference(item: "GitHub", field: "password"))
        XCTAssertEqual(SecretReference("sw://GitHub"), SecretReference(item: "GitHub", field: "password"))
        XCTAssertEqual(SecretReference("SW://AWS%20prod/Secret%20Key"), SecretReference(item: "AWS prod", field: "Secret Key"))
        XCTAssertEqual(SecretReference("sw://a%2Fb/totp/"), SecretReference(item: "a/b", field: "totp"))
        XCTAssertEqual(SecretReference("sw://x/custom/with/slash")?.field, "custom/with/slash")
        XCTAssertNil(SecretReference("sw:///password"))
        XCTAssertNil(SecretReference("https://github.com"))
        XCTAssertNil(SecretReference("plain value"))
        let r = SecretReference(item: "AWS prod/eu", field: "API key")
        XCTAssertEqual(r.description, "sw://AWS%20prod%2Feu/API%20key")
        XCTAssertEqual(SecretReference(r.description), r)
    }

    func testDotEnv() {
        let text = """
        # comment
        export TOKEN=sw://GitHub/password
        PLAIN = hello world # trailing
        QUOTED="a # b\\nc"
        SINGLE='x=y'
        bad line
        1-BAD=x
        EMPTY=
        """
        let parsed = DotEnv.parse(text)
        XCTAssertEqual(parsed.map(\.key), ["TOKEN", "PLAIN", "QUOTED", "SINGLE", "EMPTY"])
        XCTAssertEqual(parsed.map(\.value), ["sw://GitHub/password", "hello world", "a # b\nc", "x=y", ""])
    }

    func mask(_ chunks: [String], _ secrets: [String]) -> String {
        var m = SecretMasker(secrets: secrets)
        var out = Data()
        for c in chunks { out += m.feed(Data(c.utf8)) }
        out += m.finish()
        return String(decoding: out, as: UTF8.self)
    }

    func testMaskerHidesSecretsAcrossChunks() {
        let p = SecretMasker.placeholder
        XCTAssertEqual(mask(["token=hunter22 ok"], ["hunter22"]), "token=\(p) ok")
        XCTAssertEqual(mask(["token=hun", "ter", "22 ok"], ["hunter22"]), "token=\(p) ok")
        XCTAssertEqual(mask(["hunter2", "x"], ["hunter22"]), "hunter2x")
        XCTAssertEqual(mask(["ends with hunt"], ["hunter22"]), "ends with hunt")
        XCTAssertEqual(mask(["abcd", "xyz"], ["abcdef", "abcd"]), "\(p)xyz")
        XCTAssertEqual(mask(["ab", "cd"], ["abcdef", "abcd"]), p)
        XCTAssertEqual(mask(["a1b2 a1b2a1b2"], ["a1b2"]), "\(p) \(p)\(p)")
        XCTAssertEqual(mask(["pin 123 stays"], ["123"]), "pin 123 stays")
        XCTAssertEqual(mask(["no secrets"], []), "no secrets")
        XCTAssertEqual(mask(["pässwörd!"], ["pässwörd"]), "\(p)!")
        XCTAssertEqual(mask(["user alice", "123! end"], ["alice", "alice123!"]), "user \(p) end")
        XCTAssertEqual(mask(["user alice", " end"], ["alice", "alice123!"]), "user \(p) end")
    }

    func testWireRoundTripOverSocket() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sw-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("a.sock").path
        let server = try AgentSocket.listen(path: path)
        defer { close(server) }
        var mode = stat()
        XCTAssertEqual(stat(path, &mode), 0)
        XCTAssertEqual(mode.st_mode & 0o777, 0o600)

        let done = expectation(description: "served")
        Thread.detachNewThread {
            guard let c = AgentSocket.accept(server) else { return }
            defer { close(c) }
            while let req = try? AgentWire.receive(AgentRequest.self, fd: c) {
                try? AgentWire.send(AgentResponse(message: "\(req.op.rawValue):\(req.command?.joined(separator: " ") ?? "")"), fd: c)
            }
            done.fulfill()
        }
        let fd = try AgentSocket.connect(path: path)
        try AgentWire.send(AgentRequest(op: .resolve, refs: ["A": "sw://x"], command: ["echo", "hi"]), fd: fd)
        XCTAssertEqual(try AgentWire.receive(AgentResponse.self, fd: fd)?.message, "resolve:echo hi")
        try AgentWire.send(AgentRequest(op: .status), fd: fd)
        XCTAssertEqual(try AgentWire.receive(AgentResponse.self, fd: fd)?.message, "status:")
        close(fd)
        wait(for: [done], timeout: 5)
    }
}
