import Foundation

/// `sw://<item>/<field>`: an item name or id and a field, percent-encoded where they contain `/`.
/// The field defaults to `password`.
public struct SecretReference: Hashable, Sendable, CustomStringConvertible {
    public static let scheme = "sw://"

    public var item: String
    public var field: String

    public init(item: String, field: String = "password") {
        self.item = item
        self.field = field
    }

    public init?(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.lowercased().hasPrefix(Self.scheme) else { return nil }
        let rest = s.dropFirst(Self.scheme.count)
        let parts = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = parts.first, let item = String(first).removingPercentEncoding?.trimmingCharacters(in: .whitespaces), !item.isEmpty else {
            return nil
        }
        var field = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? "") : ""
        field = field.trimmingCharacters(in: .whitespaces)
        if field.hasSuffix("/") { field.removeLast() }
        self.item = item
        self.field = field.isEmpty ? "password" : field
    }

    public static func isReference(_ s: String) -> Bool { s.lowercased().hasPrefix(scheme) }

    public var description: String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        let i = item.addingPercentEncoding(withAllowedCharacters: allowed) ?? item
        let f = field.addingPercentEncoding(withAllowedCharacters: allowed) ?? field
        return Self.scheme + i + "/" + f
    }
}

/// Minimal `.env` reader: `KEY=value`, optional `export`, quotes and `#` comments.
public enum DotEnv {
    public static func parse(_ text: String) -> [(key: String, value: String)] {
        var out: [(String, String)] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { continue }
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if let q = value.first, q == "\"" || q == "'", let end = value.dropFirst().firstIndex(of: q) {
                let inner = String(value[value.index(after: value.startIndex) ..< end])
                value = q == "\"" ? inner.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\\"", with: "\"") : inner
            } else if let hash = value.range(of: " #") {
                value = value[..<hash.lowerBound].trimmingCharacters(in: .whitespaces)
            }
            out.append((key, value))
        }
        return out
    }
}

/// Replaces secrets in a byte stream, holding back bytes that could be the start of a secret split across reads.
public struct SecretMasker {
    public static let placeholder = "<concealed by Swiftwarden>"
    public static let minLength = 4

    private let secrets: [[UInt8]]
    private let mask = Array(placeholder.utf8)
    private var pending: [UInt8] = []

    public init(secrets: [String]) {
        self.secrets = Set(secrets).map { Array($0.utf8) }.filter { $0.count >= Self.minLength }.sorted { $0.count > $1.count }
    }

    public var isEmpty: Bool { secrets.isEmpty }

    public mutating func feed(_ chunk: Data) -> Data {
        guard !secrets.isEmpty else { return chunk }
        return process(pending + [UInt8](chunk), final: false)
    }

    public mutating func finish() -> Data { process(pending, final: true) }

    private mutating func process(_ buf: [UInt8], final: Bool) -> Data {
        pending = []
        var out: [UInt8] = []
        out.reserveCapacity(buf.count)
        var i = 0
        scan: while i < buf.count {
            // A longer secret that may continue in the next read wins over a shorter one that already matches.
            if !final, secrets.contains(where: { i + $0.count > buf.count && buf[i...].elementsEqual($0.prefix(buf.count - i)) }) {
                pending = Array(buf[i...])
                break
            }
            for s in secrets where i + s.count <= buf.count && buf[i ..< i + s.count].elementsEqual(s) {
                out += mask
                i += s.count
                continue scan
            }
            out.append(buf[i])
            i += 1
        }
        return Data(out)
    }
}
